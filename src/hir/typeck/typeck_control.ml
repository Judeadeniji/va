open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let is_narrowing ctx env (cond0 : Ast.expr) =
  let rec go neg (cond : Ast.expr) =
    match cond.edesc with
    | Ast.Expr_unary (Ast.Not, inner) -> go (not neg) inner
    | Ast.Expr_binary
        ( Ast.Is_type,
          { Ast.edesc = Ast.Expr_name [ id ]; _ },
          { Ast.edesc = Ast.Expr_type member_ast; _ } ) -> (
        match Name_res.lookup env id.name with
        | Some sym ->
            let member = T.resolve_ty ctx member_ast in
            let remaining =
              match sym.sty with
              | Hir.Ty_union members -> (
                  match
                    List.filter (fun m -> not (T.ty_equal m member)) members
                  with
                  | [ single ] -> single
                  | rest -> Hir.Ty_union rest)
              | Hir.Ty_error_union (success, set) ->
                  if T.ty_equal member success then
                    match set with
                    | [ single ] -> Hir.Ty_named single
                    | _ -> Hir.Ty_error
                  else success
              | Hir.Ty_optional inner ->
                  if member = Hir.Ty_null then inner else Hir.Ty_null
              | _ -> sym.sty
            in
            if neg then Some (id.name, remaining, member, sym.sspan)
            else Some (id.name, member, remaining, sym.sspan)
        | None -> None)
    | _ -> None
  in
  go false cond0

(* Compile-time-known condition for branch pruning. A plain [if] only
   prunes when the condition depends on a type ([T == i32],
   [@type_eq], [@size_of(T)] and friends), because that is what makes
   the untaken branch invalid for other instantiations. A
   [comptime if] prunes whenever the condition is known at compile
   time. Anything else keeps both branches checked, exactly as
   before. The untaken branch is parsed but not typechecked. *)
let cond_depends_on_type (cond : Ast.expr) =
  let rec go (e : Ast.expr) =
    match e.edesc with
    | Ast.Expr_intrinsic (id, args) ->
        List.mem id.name
          [
            "type_eq";
            "size_of";
            "align_of";
            "offset_of";
            "type_info";
            "is_zero_valid";
            "is_any_bits_valid";
          ]
        || List.exists go args
    | Ast.Expr_binary ((Ast.Eq | Ast.Not_eq), a, b) ->
        let type_shaped (x : Ast.expr) =
          match x.edesc with
          | Ast.Expr_type _ -> true
          | Ast.Expr_name path -> (
              match List.rev path with
              | last :: _ ->
                  String.length last.name > 0
                  && last.name.[0] >= 'A'
                  && last.name.[0] <= 'Z'
                  || List.mem last.name
                       [
                         "i8";
                         "i16";
                         "i32";
                         "i64";
                         "isize";
                         "u8";
                         "u16";
                         "u32";
                         "u64";
                         "usize";
                         "f32";
                         "f64";
                         "bool";
                         "char";
                         "str";
                         "void";
                         "never";
                         "error";
                         "type";
                       ]
              | [] -> false)
          | Ast.Expr_field (_, field) ->
              String.length field.name > 0
              && field.name.[0] >= 'A'
              && field.name.[0] <= 'Z'
          | Ast.Expr_call (callee, _) -> go callee
          | _ -> false
        in
        type_shaped a || type_shaped b || go a || go b
    | Ast.Expr_binary (_, a, b) -> go a || go b
    | Ast.Expr_unary (_, a) -> go a
    | Ast.Expr_call (callee, args) ->
        go callee || List.exists (fun (a : Ast.arg) -> go a.arg_expr) args
    | Ast.Expr_field (recv, _) -> go recv
    | Ast.Expr_index (recv, idx) -> go recv || go idx
    | Ast.Expr_slice (recv, lo, hi, _) ->
        go recv
        || Option.fold ~none:false ~some:go lo
        || Option.fold ~none:false ~some:go hi
    | Ast.Expr_propagate a | Ast.Expr_unwrap_optional a -> go a
    | Ast.Expr_list elems -> List.exists go elems
    | _ -> false
  in
  go cond

let known_cond ctx (ife : Ast.if_expr) (hcond : Hir.expr) : bool option =
  if ife.if_capture <> None then None
  else if (not ife.if_comptime) && not (cond_depends_on_type ife.if_cond) then
    None
  else
    (* A condition the checker already folded to a literal, such as
       [@type_eq(value, i32)] reflection, decides the branch here.
       The evaluator below cannot see the value's type. *)
    match hcond.edesc with
    | Hir.Expr_literal (Hir.Lit_bool, "true") -> Some true
    | Hir.Expr_literal (Hir.Lit_bool, "false") -> Some false
    | _ -> (
        match
          Typeck_comptime.eval_result ~consts:ctx.comptime_consts
            ~const_widths:ctx.const_widths ~fns:ctx.comptime_fns
            ~layout:(Typeck_layout.layout_of_ast_ty ctx)
            ~offset:(Typeck_layout.offset_of_ast_ty ctx)
            ~type_pred:(Typeck_mem_gate.type_pred_of_ast ctx)
            ~type_eq:(Typeck_mem_gate.type_eq_of_ast ctx)
            ~vec_shape:(Typeck_layout.vec_shape_of_ast_ty ctx)
            ife.if_cond
        with
        | Ok (Typeck_comptime.VBool b) -> Some b
        | _ -> None)

let check_if_both checker ctx env ~expected (ife : Ast.if_expr) span ~check_expr
    (hcond : Hir.expr) capture_ty =
  let then_env =
    match (ife.if_capture, capture_ty) with
    | Some id, Some ty ->
        check_import_shadow ctx id.name id.nspan;
        fst
          (Name_res.define (Name_res.push_scope env)
             {
               Name_res.sname = id.name;
               sty = ty;
               smutable = false;
               skind = Name_res.Local;
               sdecl = Name_res.Decl_pattern;
               svis = Hir.Private;
               sspan = id.nspan;
             })
    | _ -> env
  in
  let then_ctx, else_ctx =
    match
      match is_narrowing ctx env ife.if_cond with
      | Some _ as r -> r
      | None -> narrowing_of ctx env ife.if_cond
    with
    | Some (name, err_ty, success, bspan) ->
        ( {
            ctx with
            narrowing = (name, err_ty, ref true, bspan) :: ctx.narrowing;
          },
          {
            ctx with
            narrowing = (name, success, ref true, bspan) :: ctx.narrowing;
          } )
    | None -> (ctx, ctx)
  in
  let then_ctx =
    match ife.if_capture with
    | Some id -> Typeck_stmt_const.shadow_comptime then_ctx [ id.name ]
    | None -> then_ctx
  in
  let hthen = checker.block then_ctx then_env ~expected ife.if_then in
  let helse, else_ty =
    match ife.if_else with
    | None -> (None, Hir.Ty_void)
    | Some (Ast.Else_block b) ->
        let hb = checker.block else_ctx env ~expected b in
        (Some (Hir.Else_block hb), hb.Hir.bty)
    | Some (Ast.Else_if x) ->
        let hx : Hir.expr = check_expr else_ctx env ~expected x in
        (Some (Hir.Else_if hx), hx.ety)
  in
  let ty =
    match T.unify ctx hthen.Hir.bty else_ty with
    | Some t -> t
    | None ->
        if ife.if_else <> None then
          error ctx "E0300" span
            ("if branches have different types: "
            ^ Hir_pp.ty_to_string hthen.Hir.bty
            ^ " and "
            ^ Hir_pp.ty_to_string else_ty);
        hthen.Hir.bty
  in
  mk ty
    (Hir.Expr_if
       ( hcond,
         Option.map (fun id -> id.Ast.name) ife.if_capture,
         hthen,
         helse,
         false ))
    span

let check_if checker ctx env ~expected (ife : Ast.if_expr) span ~check_expr =
  let hcond : Hir.expr =
    check_expr ctx env ~expected:(Some Hir.Ty_bool) ife.if_cond
  in
  let capture_ty, cond_ok =
    match (ife.if_capture, hcond.ety) with
    | Some _, Hir.Ty_optional inner -> (Some inner, true)
    | Some _, Hir.Ty_error_union (success, _) -> (Some success, true)
    | Some _, _ ->
        error ctx "E0304" ife.if_cond.espan
          "if capture |x| requires a ?T or T | E condition";
        (None, false)
    | None, Hir.Ty_bool -> (None, true)
    | None, Hir.Ty_optional _ ->
        error ctx "E0304" ife.if_cond.espan
          "optional condition needs a capture: if (x) |value|";
        (None, false)
    | None, t ->
        if t <> Hir.Ty_invalid then
          error ctx "E0304" ife.if_cond.espan
            ("if condition must be bool, found " ^ Hir_pp.ty_to_string t ^ "");
        (None, false)
  in
  ignore cond_ok;
  (* A pruned conditional stays a conditional in HIR, with the untaken
     side empty. Across instantiations both sides are possible, so
     code after an early return in the taken side is not unreachable;
     it is the fallback for other types. The pruned flag carries
     that through lowering so reachability analysis, which only sees
     this instantiation, does not treat the fallback as dead. *)
  let empty_block : Hir.block =
    { Hir.bstmts = []; bty = Hir.Ty_void; bspan = span }
  in
  (* The taken side may diverge (return) while the untaken side,
     empty here, falls through in other instantiations. The
     conditional as a whole therefore does not diverge in statement
     position, and code after it is the fallback, not dead code. *)
  let pruned_ty bty =
    match (bty, expected) with
    | Hir.Ty_never, None -> Hir.Ty_void
    | Hir.Ty_never, Some Hir.Ty_void -> Hir.Ty_void
    | ty, _ -> ty
  in
  match known_cond ctx ife hcond with
  | Some true ->
      let hb = checker.block ctx env ~expected ife.if_then in
      mk (pruned_ty hb.Hir.bty)
        (Hir.Expr_if (hcond, None, hb, Some (Hir.Else_block empty_block), true))
        span
  | Some false -> (
      match ife.if_else with
      | None ->
          mk Hir.Ty_void
            (Hir.Expr_if (hcond, None, empty_block, None, true))
            span
      | Some (Ast.Else_block b) ->
          let hb = checker.block ctx env ~expected b in
          mk (pruned_ty hb.Hir.bty)
            (Hir.Expr_if
               (hcond, None, empty_block, Some (Hir.Else_block hb), true))
            span
      | Some (Ast.Else_if x) ->
          let hx : Hir.expr = check_expr ctx env ~expected x in
          mk (pruned_ty hx.ety)
            (Hir.Expr_if (hcond, None, empty_block, Some (Hir.Else_if hx), true))
            span)
  | None ->
      check_if_both checker ctx env ~expected ife span ~check_expr hcond
        capture_ty

let check_switch_value checker ctx env ~expected scrut arms span ~check_expr
    (hscrut : Hir.expr) =
  let seen_variants = ref [] in
  let seen_types = ref [] in
  let has_catchall = ref false in
  let harms =
    List.map
      (fun (arm : Ast.arm) ->
        let arm_env, hpat, payload =
          match arm.arm_pat with
          | None ->
              if arm.arm_guard = None then has_catchall := true;
              (env, None, [])
          | Some pat ->
              let env', hpat = checker.pattern ctx env hscrut.ety false pat in
              (match pat.pat_desc with
              | Ast.Pat_path path ->
                  let names = path_names path in
                  let variant = List.hd (List.rev names) in
                  if arm.arm_guard = None then (
                    if List.mem variant !seen_variants then
                      error ctx "E0316" arm.arm_span
                        ("duplicate switch arm for `" ^ variant ^ "`");
                    seen_variants := variant :: !seen_variants)
              | Ast.Pat_wildcard ->
                  if arm.arm_guard = None then has_catchall := true
              | Ast.Pat_literal lit ->
                  if arm.arm_guard = None then
                    seen_variants := lit.ltext :: !seen_variants
              | Ast.Pat_type _ ->
                  if arm.arm_guard = None then (
                    if List.exists (T.ty_equal hpat.Hir.pty) !seen_types then
                      error ctx "E0316" arm.arm_span
                        ("duplicate switch arm for type `"
                        ^ Hir_pp.ty_to_string hpat.Hir.pty
                        ^ "`");
                    seen_types := hpat.Hir.pty :: !seen_types)
              | _ -> ());
              let payload_fields =
                match pat.pat_desc with
                | Ast.Pat_type _ ->
                    if arm.arm_payload = [] then []
                    else
                      [
                        {
                          Hir.fname = "";
                          fvis = Hir.Private;
                          fty = hpat.Hir.pty;
                          foptional = false;
                          fspan = pat.pat_span;
                        };
                      ]
                | Ast.Pat_path path -> (
                    let names = path_names path in
                    let variant = List.hd (List.rev names) in
                    let enum_path =
                      match hscrut.ety with
                      | Hir.Ty_named path -> path
                      | _ -> List.rev (List.tl (List.rev names))
                    in
                    match T.enum_variants ctx enum_path with
                    | Some (_, variants) -> (
                        match
                          List.find_opt
                            (fun v -> v.Hir.vname = variant)
                            variants
                        with
                        | Some v -> v.Hir.vpayload
                        | None -> [])
                    | None -> [])
                | _ -> []
              in
              if
                List.length arm.arm_payload <> List.length payload_fields
                && (arm.arm_payload <> [] || payload_fields <> [])
              then
                error ctx "E0316" arm.arm_span
                  "switch payload bindings do not match the variant payload";
              let payload =
                List.mapi
                  (fun i id ->
                    match List.nth_opt payload_fields i with
                    | Some field -> (field.Hir.fname, id.Ast.name, field.Hir.fty)
                    | None -> (id.Ast.name, id.Ast.name, Hir.Ty_invalid))
                  arm.arm_payload
              in
              let arm_env =
                List.fold_left2
                  (fun env id (_, _, ty) ->
                    check_import_shadow ctx id.Ast.name id.nspan;
                    let env', duplicate =
                      Name_res.define env
                        {
                          Name_res.sname = id.Ast.name;
                          sty = ty;
                          smutable = false;
                          skind = Name_res.Local;
                          sdecl = Name_res.Decl_pattern;
                          svis = Hir.Private;
                          sspan = id.nspan;
                        }
                    in
                    if duplicate then
                      error ctx "E0201" id.nspan
                        ("duplicate switch payload binding `" ^ id.name ^ "`");
                    env')
                  (Name_res.push_scope env') arm.arm_payload payload
              in
              (arm_env, Some hpat, payload)
        in
        let arm_ctx =
          let ctx =
            match (scrut.Ast.edesc, arm.arm_pat) with
            | Ast.Expr_name [ id ], Some { Ast.pat_desc = Ast.Pat_type _; _ }
              -> (
                match (hpat, Name_res.lookup env id.name) with
                | Some hp, Some sym ->
                    {
                      ctx with
                      narrowing =
                        (id.name, hp.Hir.pty, ref true, sym.Name_res.sspan)
                        :: ctx.narrowing;
                    }
                | _ -> ctx)
            | _ -> ctx
          in
          Typeck_stmt_const.shadow_comptime ctx
            (List.map (fun (id : Ast.ident) -> id.name) arm.arm_payload
            @
            match arm.arm_pat with
            | Some pat -> Typeck_stmt_const.pattern_names pat
            | None -> [])
        in
        let hguard =
          Option.map
            (fun (g : Ast.expr) ->
              let hg : Hir.expr =
                check_expr arm_ctx arm_env ~expected:(Some Hir.Ty_bool) g
              in
              if hg.ety <> Hir.Ty_bool && hg.ety <> Hir.Ty_invalid then
                error ctx "E0304" g.espan "switch guard must be bool";
              hg)
            arm.arm_guard
        in
        let hbody = checker.block arm_ctx arm_env ~expected arm.arm_body in
        {
          Hir.apat = hpat;
          aguard = hguard;
          apayload = payload;
          abody = hbody;
          aspan = arm.arm_span;
        })
      arms
  in
  (match hscrut.ety with
  | Hir.Ty_named path -> (
      match T.enum_variants ctx path with
      | Some (_, variants) ->
          let missing =
            List.filter
              (fun v -> not (List.mem v.Hir.vname !seen_variants))
              variants
          in
          if missing <> [] && not !has_catchall then
            error ctx "E0316" span
              ("non-exhaustive switch over "
              ^ Hir_pp.ty_to_string hscrut.ety
              ^ ": missing "
              ^ String.concat ", " (List.map (fun v -> v.Hir.vname) missing)
              ^ "")
      | None -> (
          match builtin_variants path with
          | Some variants ->
              let missing =
                List.filter (fun v -> not (List.mem v !seen_variants)) variants
              in
              if missing <> [] && not !has_catchall then
                error ctx "E0316" span
                  ("non-exhaustive switch over "
                  ^ Hir_pp.ty_to_string hscrut.ety
                  ^ ": missing " ^ String.concat ", " missing
                  ^ ". Add a case for each missing variant, or an else arm")
          | None -> ()))
  | Hir.Ty_bool ->
      if
        (not !has_catchall)
        && not
             (List.mem "true" !seen_variants && List.mem "false" !seen_variants)
      then error ctx "E0316" span "non-exhaustive switch over bool"
  | Hir.Ty_union members
    when List.for_all (function Hir.Ty_literal _ -> true | _ -> false) members
    ->
      let missing =
        List.filter_map
          (function
            | Hir.Ty_literal lit when not (List.mem lit !seen_variants) ->
                Some lit
            | _ -> None)
          members
      in
      if missing <> [] && not !has_catchall then
        error ctx "E0316" span
          ("non-exhaustive switch over literal union: missing "
         ^ String.concat ", " missing ^ "")
  | Hir.Ty_union members ->
      let missing =
        List.filter
          (fun m -> not (List.exists (T.ty_equal m) !seen_types))
          members
      in
      if missing <> [] && not !has_catchall then
        error ctx "E0316" span
          ("non-exhaustive switch over "
          ^ Hir_pp.ty_to_string hscrut.ety
          ^ ": missing "
          ^ String.concat ", "
              (List.map
                 (fun m -> "`case " ^ Hir_pp.ty_to_string m ^ "`")
                 missing)
          ^ ", or add an `else` arm")
  | Hir.Ty_error_union (success, set) ->
      let covered_success = List.exists (T.ty_equal success) !seen_types in
      let covered_error =
        List.exists (T.ty_equal Hir.Ty_error) !seen_types
        || set <> []
           && List.for_all
                (fun path ->
                  List.exists (T.ty_equal (Hir.Ty_named path)) !seen_types)
                set
      in
      if not (!has_catchall || (covered_success && covered_error)) then
        error ctx "E0316" span
          "non-exhaustive switch over an error union: cover the \
           success            type and the error type with `case` arms, or add \
           an `else` arm"
  | Hir.Ty_optional inner ->
      let covered =
        List.exists (T.ty_equal inner) !seen_types
        && List.exists (T.ty_equal Hir.Ty_null) !seen_types
      in
      if not (!has_catchall || covered) then
        error ctx "E0316" span
          "non-exhaustive switch over an optional: cover the value type \
           and            `null` with `case` arms, or add an `else` arm"
  | Hir.Ty_error ->
      if not !has_catchall then
        error ctx "E0316" span
          "this switch needs an `else` arm to cover errors it does not name"
  | _ ->
      if not !has_catchall then
        error ctx "E0316" span
          "this switch needs an `else` arm, because the value being matched is \
           not an enum with a fixed set of cases");
  let ty =
    match harms with
    | [] -> Hir.Ty_void
    | first :: rest ->
        List.fold_left
          (fun acc (arm : Hir.arm) ->
            match T.unify ctx acc arm.abody.Hir.bty with
            | Some t -> t
            | None ->
                error ctx "E0300" arm.aspan "switch arms have different types";
                acc)
          first.abody.Hir.bty rest
  in
  mk ty (Hir.Expr_switch (hscrut, harms)) span

let check_switch checker ctx env ~expected scrut arms span ~check_expr =
  let hscrut : Hir.expr = check_expr ctx env ~expected:None scrut in
  if hscrut.ety = Hir.Ty_type then (
    (* Switch over a type: [switch T { case i32 { ... } else { ... } }].
       Only the selected arm body is typechecked, so each arm may use
       operations that only make sense for its type. Case types
       themselves always resolve, duplicates are an error, and an
       [else] arm is required because the set of types is open-ended. *)
    let scrut_ty = Typeck_ops.denoted_type ctx scrut hscrut in
    (match scrut_ty with
    | None ->
        error ctx "E0305" scrut.espan
          "this switch is over a type, but the type cannot be determined here. \
           Switch over a type parameter or a written type, for example `switch \
           T` or `switch i32`"
    | Some _ -> ());
    let seen = ref [] in
    let has_else = ref false in
    let selected = ref None in
    let else_arm = ref None in
    List.iter
      (fun (arm : Ast.arm) ->
        (match arm.arm_guard with
        | Some g ->
            error ctx "E0316" g.espan
              "a switch over a type cannot have a guard: the case type already \
               decides the arm. Remove the guard, or put the condition inside \
               the arm"
        | None -> ());
        if arm.arm_payload <> [] then
          error ctx "E0316" arm.arm_span
            "a switch over a type cannot bind a payload, because there is no \
             value to bind. Remove the `=> |...|` part";
        match arm.arm_pat with
        | None ->
            has_else := true;
            if !else_arm = None then else_arm := Some arm
        | Some { Ast.pat_desc = Ast.Pat_type _; _ }
        | Some { Ast.pat_desc = Ast.Pat_path _; _ } -> (
            (* A dotted path parses as a variant pattern, because the
               parser cannot tell a module type from an enum variant.
               In a switch over a type it names the type. *)
            let ty =
              match arm.arm_pat with
              | Some { Ast.pat_desc = Ast.Pat_type ty; _ } -> ty
              | Some { Ast.pat_desc = Ast.Pat_path path; pat_span } ->
                  { Ast.tdesc = Ast.Ty_name path; tspan = pat_span }
              | _ -> assert false
            in
            let case_ty = T.resolve_ty ctx ty in
            if List.exists (T.ty_equal case_ty) !seen then
              error ctx "E0316" arm.arm_span
                ("duplicate switch arm for type `"
                ^ Hir_pp.ty_to_string case_ty
                ^ "`");
            seen := case_ty :: !seen;
            match scrut_ty with
            | Some st when T.ty_equal st case_ty && !selected = None ->
                selected := Some arm
            | _ -> ())
        | Some { Ast.pat_desc = Ast.Pat_wildcard; _ } ->
            has_else := true;
            if !else_arm = None then else_arm := Some arm
        | Some pat ->
            error ctx "E0316" pat.pat_span
              "a switch over a type takes `case Type` arms and an `else` arm, \
               for example `case i32 { ... }`")
      arms;
    if not !has_else then
      error ctx "E0316" span
        "this switch over a type needs an `else` arm, because there are always \
         types it does not name";
    match match !selected with Some _ as a -> a | None -> !else_arm with
    | Some arm ->
        let arm_env =
          List.fold_left
            (fun env (id : Ast.ident) ->
              fst
                (Name_res.define (Name_res.push_scope env)
                   {
                     Name_res.sname = id.name;
                     sty = Hir.Ty_invalid;
                     smutable = false;
                     skind = Name_res.Local;
                     sdecl = Name_res.Decl_pattern;
                     svis = Hir.Private;
                     sspan = id.nspan;
                   }))
            env arm.arm_payload
        in
        let hb = checker.block ctx arm_env ~expected arm.arm_body in
        (* As with a pruned [if], the selected arm stays conditional in
           HIR, marked pruned, so a fallback after an early return is
           not unreachable: other instantiations take other arms. *)
        let lit =
          {
            Hir.ety = Hir.Ty_bool;
            edesc = Hir.Expr_literal (Hir.Lit_bool, "true");
            espan = scrut.espan;
          }
        in
        let cond = lit in
        let empty_block : Hir.block =
          { Hir.bstmts = []; bty = Hir.Ty_void; bspan = span }
        in
        mk
          (match (hb.Hir.bty, expected) with
          | Hir.Ty_never, None -> Hir.Ty_void
          | Hir.Ty_never, Some Hir.Ty_void -> Hir.Ty_void
          | ty, _ -> ty)
          (Hir.Expr_if (cond, None, hb, Some (Hir.Else_block empty_block), true))
          span
    | None ->
        let hb : Hir.block =
          { Hir.bstmts = []; bty = Hir.Ty_void; bspan = span }
        in
        mk Hir.Ty_void (Hir.Expr_block hb) span)
  else
    check_switch_value checker ctx env ~expected scrut arms span ~check_expr
      hscrut

let check_while checker ctx env label (cond : Ast.expr) capture
    (body : Ast.block) span ~check_expr =
  let hcond : Hir.expr = check_expr ctx env ~expected:(Some Hir.Ty_bool) cond in
  let body_env =
    match (capture, hcond.ety) with
    | Some id, Hir.Ty_optional inner ->
        check_import_shadow ctx id.Ast.name id.nspan;
        fst
          (Name_res.define (Name_res.push_scope env)
             {
               Name_res.sname = id.Ast.name;
               sty = inner;
               smutable = false;
               skind = Name_res.Local;
               sdecl = Name_res.Decl_pattern;
               svis = Hir.Private;
               sspan = id.nspan;
             })
    | Some id, _ ->
        error ctx "E0304" cond.espan "while capture requires a ?T condition";
        ignore id;
        env
    | None, Hir.Ty_bool -> env
    | None, t ->
        if t <> Hir.Ty_invalid then
          error ctx "E0304" cond.espan
            ("while condition must be bool, found " ^ Hir_pp.ty_to_string t);
        env
  in
  let label = Option.map (fun id -> id.Ast.name) label in
  let break_ty = ref None in
  (* Back edge: assignments in the body invalidate outer narrowing for
     every iteration, including reads before the assignment. *)
  List.iter (invalidate_narrowing_name ctx) (mutated_names body);
  let ctx =
    match is_narrowing ctx env cond with
    | Some (name, then_ty, _, bspan) ->
        {
          ctx with
          narrowing = (name, then_ty, ref true, bspan) :: ctx.narrowing;
        }
    | None -> ctx
  in
  let ctx' =
    Typeck_stmt_const.shadow_comptime
      { ctx with loops = (label, break_ty) :: ctx.loops }
      (match capture with Some id -> [ id.Ast.name ] | None -> [])
  in
  let hbody = checker.block ctx' body_env ~expected:None body in
  let ty = Option.value !break_ty ~default:Hir.Ty_void in
  mk ty
    (Hir.Expr_while
       (label, hcond, Option.map (fun id -> id.Ast.name) capture, hbody))
    span

let check_closure checker ctx env ~expected (sig_ : Ast.fn_sig)
    (body : Ast.block) span ~check_expr =
  ignore check_expr;
  let fn_ty = T.fn_ty_of_sig ctx sig_ in
  let params =
    List.mapi
      (fun i (p : Ast.param) ->
        let hp = T.resolve_param ctx p in
        ( Option.value hp.Hir.pname ~default:"_",
          hp.Hir.pty,
          (* First parameter of a sync callback is the callback-bound
             place/view (decision 0088). *)
          ctx.callback_place && i = 0 ))
      sig_.params
  in
  let body_env =
    List.fold_left
      (fun env (name, ty, _) ->
        check_import_shadow ctx name span;
        fst
          (Name_res.define env
             {
               Name_res.sname = name;
               sty = ty;
               smutable = false;
               skind = Name_res.Param;
               sdecl = Name_res.Decl_param;
               svis = Hir.Private;
               sspan = span;
             }))
      (Name_res.push_scope env) params
  in
  let ret_expected =
    match sig_.ret with
    | Some _ -> Some fn_ty.Hir.ret
    | None -> (
        match expected with
        | Some (Hir.Ty_fn expected_fn) -> Some expected_fn.Hir.ret
        | _ -> None)
  in
  (* Captures are copies of the declared type; outer narrowing does not
     describe the captured value's type inside the closure. *)
  let ctx' =
    {
      (Typeck_stmt_const.shadow_comptime ctx
         (List.map (fun (n, _, _) -> n) params))
      with
      ret_ty = ret_expected;
      returns = ref [];
      loops = [];
      narrowing = [];
      in_fn_body = true;
      callback_place = false;
      callback_params =
        (if ctx.callback_place then
           match params with (name, _, _) :: _ -> [ name ] | [] -> []
         else ctx.callback_params);
    }
  in
  let hbody = checker.block ctx' body_env ~expected:None body in
  let ret =
    Typeck_return.finish ctx ~name:"this closure" ~span ~annotated:ret_expected
      ~returns:(List.rev !(ctx'.returns)) ~body:hbody
  in
  let hbody = { hbody with Hir.bty = Hir.Ty_void } in
  let closure_ty = { fn_ty with Hir.ret } in
  (* Capture analysis (D-FUN-2): scope-aware free-name walk. A name
     referenced before a shadowing binding is a capture; branch-local
     bindings (capture, payload, for pattern) do not leak to siblings. *)
  let referenced = ref [] in
  let rec walk_expr defined (e : Hir.expr) =
    (match e.Hir.edesc with
    | Hir.Expr_name [ name ] ->
        if not (List.mem name defined) then referenced := name :: !referenced
    | _ -> ());
    walk_desc defined e.Hir.edesc
  and walk_desc defined = function
    | Hir.Expr_literal _ | Hir.Expr_name _ | Hir.Expr_type _
    | Hir.Expr_unreachable | Hir.Expr_invalid | Hir.Expr_null
    | Hir.Expr_dot_shorthand _ ->
        ()
    | Hir.Expr_tuple_index (base, _) -> walk_expr defined base
    | Hir.Expr_field (base, _) -> walk_expr defined base
    | Hir.Expr_index (base, idx) ->
        walk_expr defined base;
        walk_expr defined idx
    | Hir.Expr_slice (base, lo, hi, _) ->
        walk_expr defined base;
        Option.iter (walk_expr defined) lo;
        Option.iter (walk_expr defined) hi
    | Hir.Expr_call (_, callee, args) ->
        walk_expr defined callee;
        List.iter (fun a -> walk_expr defined a.Hir.aexpr) args
    | Hir.Expr_unary (_, e) | Hir.Expr_propagate e | Hir.Expr_unwrap_optional e
      ->
        walk_expr defined e
    | Hir.Expr_binary (_, a, b) ->
        walk_expr defined a;
        walk_expr defined b
    | Hir.Expr_range (a, b, _) ->
        Option.iter (walk_expr defined) a;
        Option.iter (walk_expr defined) b
    | Hir.Expr_list es -> List.iter (walk_expr defined) es
    | Hir.Expr_record (_, fields) ->
        List.iter (fun (_, e) -> walk_expr defined e) fields
    | Hir.Expr_block b | Hir.Expr_unsafe b | Hir.Expr_comptime b ->
        walk_block defined b
    | Hir.Expr_if (cond, capture, then_b, else_b, _) -> (
        walk_expr defined cond;
        let then_defined =
          match capture with Some n -> n :: defined | None -> defined
        in
        walk_block then_defined then_b;
        match else_b with
        | Some (Hir.Else_block b) -> walk_block defined b
        | Some (Hir.Else_if e) -> walk_expr defined e
        | None -> ())
    | Hir.Expr_switch (scrut, arms) ->
        walk_expr defined scrut;
        List.iter
          (fun arm ->
            let arm_defined =
              List.fold_left
                (fun d (_, n, _) -> n :: d)
                defined arm.Hir.apayload
            in
            Option.iter (walk_expr arm_defined) arm.Hir.aguard;
            walk_block arm_defined arm.Hir.abody)
          arms
    | Hir.Expr_while (_, cond, capture, body) ->
        walk_expr defined cond;
        let body_defined =
          match capture with Some n -> n :: defined | None -> defined
        in
        walk_block body_defined body
    | Hir.Expr_closure (_, cparams, ccaptures, cbody) ->
        (* Nested captures are references in this scope; nested params
           are defined only inside the nested body. *)
        List.iter
          (fun (n, _) ->
            if not (List.mem n defined) then referenced := n :: !referenced)
          ccaptures;
        walk_block (List.map (fun (n, _, _) -> n) cparams @ defined) cbody
    | Hir.Expr_intrinsic (_, _, _, args) -> List.iter (walk_expr defined) args
    | Hir.Expr_asm (_, operands) ->
        List.iter (fun (e, _) -> walk_expr defined e) operands
  and pat_names (p : Hir.pattern) =
    match p.Hir.pdesc with
    | Hir.Pat_name n -> [ n ]
    | Hir.Pat_tuple ps -> List.concat_map pat_names ps
    | Hir.Pat_record (_, fields) ->
        List.concat_map (fun (_, p) -> pat_names p) fields
    | Hir.Pat_wildcard | Hir.Pat_literal _ | Hir.Pat_range _ | Hir.Pat_path _
    | Hir.Pat_type _ | Hir.Pat_invalid ->
        []
  and walk_block defined (b : Hir.block) =
    ignore
      (List.fold_left
         (fun defined (stmt : Hir.stmt) ->
           match stmt.Hir.sdesc with
           | Hir.Stmt_decl item -> (
               match item.Hir.idesc with
               | Hir.Item_binding { bpattern; binit; _ } ->
                   Option.iter (walk_expr defined) binit;
                   pat_names bpattern @ defined
               | Hir.Item_fn { fname; _ } -> fname :: defined
               | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
               | Hir.Item_test _ | Hir.Item_pruned | Hir.Item_invalid ->
                   defined)
           | Hir.Stmt_expr e | Hir.Stmt_defer e | Hir.Stmt_errdefer e ->
               walk_expr defined e;
               defined
           | Hir.Stmt_assign (target, _, e) ->
               (match target with
               | Hir.Target_expr place -> walk_expr defined place
               | Hir.Target_pattern pat ->
                   List.iter
                     (fun n ->
                       if not (List.mem n defined) then
                         referenced := n :: !referenced)
                     (pat_names pat));
               walk_expr defined e;
               defined
           | Hir.Stmt_return e ->
               Option.iter (walk_expr defined) e;
               defined
           | Hir.Stmt_break (_, e) ->
               Option.iter (walk_expr defined) e;
               defined
           | Hir.Stmt_continue _ | Hir.Stmt_invalid -> defined
           | Hir.Stmt_for (_, pat, iter, body) ->
               walk_expr defined iter;
               walk_block (pat_names pat @ defined) body;
               defined)
         defined b.Hir.bstmts)
  in
  walk_block (List.map (fun (n, _, _) -> n) params) hbody;
  let captures =
    List.sort_uniq compare !referenced
    |> List.filter_map (fun name ->
        match Name_res.lookup env name with
        | Some sym
          when sym.Name_res.skind = Name_res.Local
               || sym.Name_res.skind = Name_res.Param ->
            Some (name, sym.Name_res.sty)
        | Some _ | None -> None)
  in
  if ctx.callback_place then
    List.iter
      (fun (name, ty) ->
        let bad =
          match ty with
          | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
          | Hir.Ty_fn _ ->
              Some
                "a raw pointer or function value capture could \
                 stash                   the callback place in outer storage"
          | Hir.Ty_named path ->
              let last = match List.rev path with x :: _ -> x | [] -> "" in
              let base =
                match String.index_opt last '$' with
                | Some i -> String.sub last 0 i
                | None -> last
              in
              if
                List.mem base
                  [
                    "List";
                    "Map";
                    "String";
                    "Bytes";
                    "Allocator";
                    "Reader";
                    "Writer";
                  ]
              then
                Some
                  "a container, erased allocator, or \
                   reader/writer                     capture could stash the \
                   callback place"
              else None
          | _ -> None
        in
        match bad with
        | Some why ->
            error ctx "E0515" span
              (Printf.sprintf
                 "callback capture `%s` is not allowed here, because \
                  %s.                    Capture a copy, a slice or string \
                  view for same-thread                    copying, a backdrop, \
                  or a sync share instead"
                 name why)
        | None -> ())
      captures;
  mk (Hir.Ty_fn closure_ty)
    (Hir.Expr_closure (closure_ty, params, captures, hbody))
    span
