open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let define_local ctx env name ty mutable_ span =
  check_import_shadow ctx name span;
  (* A fresh binding shadows any narrowed outer binding of the same name. *)
  let env', dup =
    Name_res.define env
      {
        Name_res.sname = name;
        sty = ty;
        smutable = mutable_;
        skind = Name_res.Local;
        svis = Hir.Private;
        sspan = span;
      }
  in
  if dup then
    error ctx "E0201" span ("redeclaration of `" ^ name ^ "` in the same scope");
  env'

let rec check_pattern checker ctx env ty mutable_ (pat : Ast.pattern) =
  let span = pat.pat_span in
  let mk_pat pdesc = { Hir.pty = ty; pdesc; pspan = span } in
  match pat.pat_desc with
  | Ast.Pat_wildcard -> (env, mk_pat Hir.Pat_wildcard)
  | Ast.Pat_name id ->
      (* A name matching an enum variant in switch position is handled by
         Pat_path; here it always binds (D-VAL-8 irrefutable bindings). *)
      ( define_local ctx env id.name ty mutable_ id.nspan,
        mk_pat (Hir.Pat_name id.name) )
  | Ast.Pat_tuple pats -> (
      match ty with
      | Hir.Ty_tuple elems when List.length elems = List.length pats ->
          let env', hpats =
            List.fold_left2
              (fun (env, acc) elem p ->
                let env', hp = check_pattern checker ctx env elem mutable_ p in
                (env', hp :: acc))
              (env, []) elems pats
          in
          (env', mk_pat (Hir.Pat_tuple (List.rev hpats)))
      | _ ->
          error ctx "E0316" span
            ("tuple pattern against non-tuple type " ^ Hir_pp.ty_to_string ty);
          (env, mk_pat Hir.Pat_invalid))
  | Ast.Pat_record (path, fields) -> (
      let names = List.map (fun (id : Ast.ident) -> id.name) path in
      match T.struct_fields ctx names with
      | Some declared ->
          let env', hfields =
            List.fold_left
              (fun (env, acc) (id, sub) ->
                match
                  List.find_opt (fun f -> f.Hir.fname = id.Ast.name) declared
                with
                | Some field ->
                    let sub_pat =
                      match sub with
                      | Some p -> p
                      | None ->
                          {
                            Ast.pat_desc = Ast.Pat_name id;
                            pat_span = id.nspan;
                          }
                    in
                    let env', hp =
                      check_pattern checker ctx env field.Hir.fty mutable_
                        sub_pat
                    in
                    (env', (id.Ast.name, hp) :: acc)
                | None ->
                    error ctx "E0203" id.nspan
                      ("unknown field `" ^ id.name ^ "` in pattern");
                    (env, acc))
              (env, []) fields
          in
          (env', mk_pat (Hir.Pat_record (names, List.rev hfields)))
      | None ->
          error ctx "E0200" span
            ("unknown struct `" ^ String.concat "." names ^ "` in pattern");
          (env, mk_pat Hir.Pat_invalid))
  | Ast.Pat_literal lit ->
      let base = Typeck_types.literal_base_ty lit.ltext in
      (match base with
      | Some b
        when not
               (T.assignable ctx b ty
               || T.assignable ctx (Hir.Ty_literal lit.ltext) ty) ->
          error ctx "E0316" span
            ("literal pattern " ^ lit.ltext ^ " does not match type "
           ^ Hir_pp.ty_to_string ty)
      | _ -> ());
      ( env,
        mk_pat (Hir.Pat_literal (Typeck_expr.literal_kind lit.lkind, lit.ltext))
      )
  | Ast.Pat_range (a, b, incl) ->
      let ha = checker.expr ctx env ~expected:(Some ty) a in
      let hb = checker.expr ctx env ~expected:(Some ty) b in
      (env, mk_pat (Hir.Pat_range (ha, hb, incl)))
  | Ast.Pat_path path -> (
      let names = List.map (fun (id : Ast.ident) -> id.name) path in
      match List.rev names with
      | variant :: _ ->
          let enum_path =
            match names with
            | [ _ ] -> ( match ty with Hir.Ty_named p -> p | _ -> names)
            | _ -> List.rev (List.tl (List.rev names))
          in
          (match T.enum_variants ctx enum_path with
          | Some (_, variants) ->
              if not (List.exists (fun v -> v.Hir.vname = variant) variants)
              then
                error ctx "E0203" span
                  ("`" ^ variant ^ "` is not a variant of "
                  ^ String.concat "." enum_path)
          | None -> (
              let builtin_path =
                match enum_path with
                | [ (("Os" | "Arch" | "Endian" | "BuildMode") as name) ] ->
                    Some [ "builtin"; name ]
                | [ "builtin"; _ ] -> Some enum_path
                | _ -> None
              in
              match
                Option.bind builtin_path Typeck_expr_common.builtin_variants
              with
              | Some variants ->
                  if not (List.mem variant variants) then
                    error ctx "E0203" span
                      ("`" ^ variant ^ "` is not a variant of "
                      ^ String.concat "." enum_path)
              | None ->
                  error ctx "E0200" span
                    ("unresolved pattern path `" ^ String.concat "." names ^ "`")
              ));
          (* Payload bindings are attached by the switch arm; bind them
             here when the variant has payload fields. *)
          let env' =
            match T.enum_variants ctx enum_path with
            | Some (_, variants) -> (
                match
                  List.find_opt (fun v -> v.Hir.vname = variant) variants
                with
                | Some v ->
                    List.fold_left
                      (fun env (f : Hir.field) ->
                        (* placeholder names replaced by arm payload ids;
                           actual binding happens in switch checking via
                           pattern env lookup fallback *)
                        ignore f;
                        env)
                      env v.Hir.vpayload
                | None -> env)
            | None -> env
          in
          (env', mk_pat (Hir.Pat_path names))
      | [] -> (env, mk_pat Hir.Pat_invalid))
  | Ast.Pat_invalid -> (env, mk_pat Hir.Pat_invalid)

let binding_kind = function
  | Ast.Bind_bare -> Hir.Bind_bare
  | Ast.Bind_const -> Hir.Bind_const
  | Ast.Bind_comptime_const -> Hir.Bind_comptime_const
  | Ast.Bind_var -> Hir.Bind_var

let visibility = function
  | Ast.Private -> Hir.Private
  | Ast.Pub -> Hir.Pub
  | Ast.Pub_package -> Hir.Pub_package

let register_alias ctx env ptr_name (init : Ast.expr) =
  let rec root (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name [ id ] -> Some id.Ast.name
    | Ast.Expr_field (r, field) -> (
        match root r with
        | Some base -> Some (base ^ "." ^ field.Ast.name)
        | None -> None)
    | Ast.Expr_index (r, _) -> root r
    | _ -> None
  in
  match init.Ast.edesc with
  | Ast.Expr_unary (Ast.Addr, operand) -> (
      match root operand with
      | Some target -> (
          let root_name =
            match String.index_opt target '.' with
            | Some i -> String.sub target 0 i
            | None -> target
          in
          match Name_res.lookup env root_name with
          | Some sym ->
              ctx.aliases :=
                (ptr_name, target, sym.Name_res.sspan, init.Ast.espan)
                :: !(ctx.aliases)
          | None -> ())
      | None -> ())
  | _ -> ()

let check_binding checker ctx env (b : Ast.binding) span =
  (match (b.bpattern.Ast.pat_desc, b.binit) with
  | Ast.Pat_name id, Some init -> register_alias ctx env id.Ast.name init
  | _ -> ());
  let annotated = Option.map (T.resolve_ty ctx) b.bty in
  let hinit = Option.map (checker.expr ctx env ~expected:annotated) b.binit in
  let ty =
    match (annotated, hinit) with
    | Some t, Some init ->
        Typeck_expr.check_assignable ctx init.espan init.ety t "binding";
        t
    | Some t, None ->
        if b.bkind <> Ast.Bind_var then
          error ctx "E0300" span "immutable binding requires an initializer";
        if not (T.zero_initializable t) then
          error ctx "E0300" span
            ("type " ^ Hir_pp.ty_to_string t
           ^ " has no valid zero value; initialize it explicitly");
        t
    | None, Some init -> init.ety
    | None, None ->
        error ctx "E0300" span "binding needs a type annotation or initializer";
        Hir.Ty_invalid
  in
  let mutable_ = b.bkind = Ast.Bind_var in
  let env', hpat = check_pattern checker ctx env ty mutable_ b.bpattern in
  ( env',
    {
      Hir.idesc =
        Hir.Item_binding
          {
            bkind = binding_kind b.bkind;
            bpattern = hpat;
            bty = ty;
            binit = hinit;
            bvis = visibility b.bvis;
          };
      ispan = span;
    } )

let rec check_block checker ctx env ~expected (block : Ast.block) : Hir.block =
  let env = Name_res.push_scope env in
  let block_diverges (b : Ast.block) =
    match List.rev b.Ast.bstmts with
    | { Ast.sdesc = Ast.Stmt_return _; _ } :: _
    | { Ast.sdesc = Ast.Stmt_break _; _ } :: _
    | { Ast.sdesc = Ast.Stmt_continue _; _ } :: _ ->
        true
    | _ -> false
  in
  (* Early-exit narrowing: if (@is_error(v)) { return } narrows v to the
     success type for the rest of the block (and symmetric else case). *)
  let ctx_after_stmt ctx env (stmt : Ast.stmt) =
    match stmt.Ast.sdesc with
    | Ast.Stmt_expr { Ast.edesc = Ast.Expr_if ife; _ } -> (
        match narrowing_of ctx env ife.Ast.if_cond with
        | Some (name, then_ty, else_ty, bspan) -> (
            if ife.Ast.if_else = None && block_diverges ife.Ast.if_then then
              {
                ctx with
                narrowing = (name, else_ty, ref true, bspan) :: ctx.narrowing;
              }
            else
              match ife.Ast.if_else with
              | Some (Ast.Else_block b) when block_diverges b ->
                  {
                    ctx with
                    narrowing =
                      (name, then_ty, ref true, bspan) :: ctx.narrowing;
                  }
              | _ -> ctx)
        | None -> ctx)
    | _ -> ctx
  in
  let rec go ctx env acc = function
    | [] -> (ctx, env, List.rev acc)
    | stmt :: rest ->
        let env', hstmts = check_stmt checker ctx env stmt in
        go (ctx_after_stmt ctx env stmt) env' (List.rev_append hstmts acc) rest
  in
  let hstmts =
    match List.rev block.bstmts with
    | { Ast.sdesc = Ast.Stmt_expr last; sspan } :: rev_rest ->
        let ctx', env', hrest = go ctx env [] (List.rev rev_rest) in
        let hlast = checker.expr ctx' env' ~expected last in
        hrest @ [ { Hir.sdesc = Hir.Stmt_expr hlast; sspan } ]
    | _ ->
        let _, _, hstmts = go ctx env [] block.bstmts in
        hstmts
  in
  let bty =
    match List.rev hstmts with
    | { Hir.sdesc = Hir.Stmt_expr e; _ } :: _ -> e.ety
    | { Hir.sdesc = Hir.Stmt_return _; _ } :: _
    | { Hir.sdesc = Hir.Stmt_break _; _ } :: _
    | { Hir.sdesc = Hir.Stmt_continue _; _ } :: _ ->
        Hir.Ty_never
    | _ -> Hir.Ty_void
  in
  { Hir.bstmts = hstmts; bty; bspan = block.bspan }

and check_stmt checker ctx env (stmt : Ast.stmt) =
  let span = stmt.sspan in
  let one desc = { Hir.sdesc = desc; sspan = span } in
  match stmt.sdesc with
  | Ast.Stmt_decl item -> (
      match item.idesc with
      | Ast.Item_binding b ->
          let env', hitem = check_binding checker ctx env b item.ispan in
          (env', [ one (Hir.Stmt_decl hitem) ])
      | Ast.Item_fn f -> (
          (* A local named function is a closure binding: it captures
             locals by copy like [fn(...) { ... }] values do, so calls
             use the closure calling convention. *)
          match f.fbody with
          | None ->
              error ctx "E0300" span
                "a function without a body cannot be declared \
                 inside                  another function. Move it to the top \
                 level of the file";
              ( env,
                [
                  one (Hir.Stmt_decl Hir.{ idesc = Item_invalid; ispan = span });
                ] )
          | Some body ->
              let closure_expr : Ast.expr =
                { Ast.edesc = Ast.Expr_closure (f.fsig, body); espan = span }
              in
              let binding : Ast.binding =
                {
                  Ast.bkind = Ast.Bind_bare;
                  bpattern =
                    {
                      Ast.pat_desc = Ast.Pat_name f.fname;
                      pat_span = f.fname.nspan;
                    };
                  bty = None;
                  binit = Some closure_expr;
                  bvis = Ast.Private;
                }
              in
              let env', hitem = check_binding checker ctx env binding span in
              (match hitem.Hir.idesc with
              | Hir.Item_binding { binit = Some init; _ } -> (
                  match init.Hir.edesc with
                  | Hir.Expr_closure (_, _, captures, _) ->
                      if List.mem_assoc f.fname.name captures then
                        error ctx "E0300" span
                          ("local function `" ^ f.fname.name
                         ^ "` cannot call itself. Move it to the top \
                            level                             of the file if \
                            it needs recursion")
                  | _ -> ())
              | _ -> ());
              (env', [ one (Hir.Stmt_decl hitem) ]))
      | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
      | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid ->
          let hitem = checker.item ctx env item in
          (* Local declarations introduce names for following statements. *)
          let env' =
            match item.idesc with
            | Ast.Item_fn f ->
                let ty =
                  match hitem.idesc with
                  | Hir.Item_fn hf ->
                      Hir.Ty_fn
                        {
                          Hir.params =
                            List.map
                              (fun p -> (p.Hir.pname, p.Hir.pty, p.Hir.prest))
                              hf.fparams;
                          ret = hf.fret;
                          variadic = hf.fvariadic;
                          comptime_params = [];
                        }
                  | _ -> Hir.Ty_invalid
                in
                define_local ctx env f.fname.name ty false f.fname.nspan
            | Ast.Item_binding _ | Ast.Item_struct _ | Ast.Item_enum _
            | Ast.Item_type_alias _ | Ast.Item_test _ | Ast.Item_comptime _
            | Ast.Item_invalid ->
                env
          in
          (env', [ one (Hir.Stmt_decl hitem) ]))
  | Ast.Stmt_expr e ->
      let he = checker.expr ctx env ~expected:None e in
      (env, [ one (Hir.Stmt_expr he) ])
  | Ast.Stmt_assign (target, op, rhs) ->
      check_assign checker ctx env target op rhs span
  | Ast.Stmt_return e ->
      if ctx.in_defer then
        error ctx "E0315" span "return inside defer is an error";
      let he = Option.map (checker.expr ctx env ~expected:ctx.ret_ty) e in
      (match (ctx.ret_ty, he) with
      | Some ret, Some value ->
          Typeck_expr.check_assignable ctx value.espan value.ety ret
            "return value"
      | Some Hir.Ty_void, None -> ()
      | Some ret, None ->
          if ret <> Hir.Ty_void then
            error ctx "E0314" span
              ("missing return value of type " ^ Hir_pp.ty_to_string ret)
      | None, _ -> ());
      (env, [ one (Hir.Stmt_return he) ])
  | Ast.Stmt_break (label, e) ->
      let label = Option.map (fun id -> id.Ast.name) label in
      if ctx.in_defer then
        error ctx "E0315" span "break inside defer is an error";
      let he = Option.map (checker.expr ctx env ~expected:None) e in
      (match
         List.find_opt (fun (l, _) -> l = label || label = None) ctx.loops
       with
      | Some (_, break_ty) -> (
          match he with
          | Some value -> (
              match !break_ty with
              | None -> break_ty := Some value.ety
              | Some existing -> (
                  match T.unify ctx existing value.ety with
                  | Some t -> break_ty := Some t
                  | None ->
                      error ctx "E0315" span
                        "break values in one loop must share a type"))
          | None -> ())
      | None ->
          if not ctx.in_comptime then
            error ctx "E0315" span "break outside a loop (or unknown label)");
      (env, [ one (Hir.Stmt_break (label, he)) ])
  | Ast.Stmt_continue label ->
      let label = Option.map (fun id -> id.Ast.name) label in
      if ctx.in_defer then
        error ctx "E0315" span "continue inside defer is an error";
      if not (List.exists (fun (l, _) -> l = label || label = None) ctx.loops)
      then error ctx "E0315" span "continue outside a loop (or unknown label)";
      (env, [ one (Hir.Stmt_continue label) ])
  | Ast.Stmt_defer e ->
      let he = checker.expr { ctx with in_defer = true } env ~expected:None e in
      (env, [ one (Hir.Stmt_defer he) ])
  | Ast.Stmt_errdefer e ->
      let he = checker.expr { ctx with in_defer = true } env ~expected:None e in
      (env, [ one (Hir.Stmt_errdefer he) ])
  | Ast.Stmt_for (label, pat, iterable, body) ->
      let label = Option.map (fun id -> id.Ast.name) label in
      let hiter = checker.expr ctx env ~expected:None iterable in
      let elem_ty =
        match hiter.ety with
        | Hir.Ty_slice (elem, _) -> elem
        | Hir.Ty_array (_, elem) -> elem
        | Hir.Ty_range elem -> elem
        | Hir.Ty_str -> Hir.Ty_char
        | t ->
            error ctx "E0305" iterable.espan
              ("for loop over non-iterable type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      let body_env, hpat =
        check_pattern checker ctx (Name_res.push_scope env) elem_ty false pat
      in
      let break_ty = ref None in
      List.iter (invalidate_narrowing_name ctx) (mutated_names body);
      let ctx' = { ctx with loops = (label, break_ty) :: ctx.loops } in
      let hbody = check_block checker ctx' body_env ~expected:None body in
      (env, [ one (Hir.Stmt_for (label, hpat, hiter, hbody)) ])
  | Ast.Stmt_invalid -> (env, [ one Hir.Stmt_invalid ])

and check_assign checker ctx env target op rhs span =
  let one desc = { Hir.sdesc = desc; sspan = span } in
  match target with
  | Ast.Target_pattern pat ->
      (* Destructuring binding or assignment (D-VAL-6): bare pattern at
         statement start binds fresh names. *)
      let hrhs = checker.expr ctx env ~expected:None rhs in
      let env', hpat = check_pattern checker ctx env hrhs.ety false pat in
      ( env',
        [
          one
            (Hir.Stmt_decl
               {
                 Hir.idesc =
                   Hir.Item_binding
                     {
                       bkind = Hir.Bind_bare;
                       bpattern = hpat;
                       bty = hrhs.ety;
                       binit = Some hrhs;
                       bvis = Hir.Private;
                     };
                 ispan = span;
               });
        ] )
  | Ast.Target_expr place -> (
      match place.edesc with
      | Ast.Expr_name [ id ] when op = Ast.Assign -> (
          match Name_res.lookup env id.name with
          | None ->
              (* Bare binding (D-VAL-1). *)
              register_alias ctx env id.name rhs;
              let hrhs = checker.expr ctx env ~expected:None rhs in
              let env' = define_local ctx env id.name hrhs.ety false id.nspan in
              ( env',
                [
                  one
                    (Hir.Stmt_decl
                       {
                         Hir.idesc =
                           Hir.Item_binding
                             {
                               bkind = Hir.Bind_bare;
                               bpattern =
                                 {
                                   Hir.pty = hrhs.ety;
                                   pdesc = Hir.Pat_name id.name;
                                   pspan = id.nspan;
                                 };
                               bty = hrhs.ety;
                               binit = Some hrhs;
                               bvis = Hir.Private;
                             };
                         ispan = span;
                       });
                ] )
          | Some sym ->
              if not sym.smutable then
                error ctx "E0307" span
                  ("cannot assign to `" ^ id.name
                 ^ "` because it was declared without `var`. Declare it as \
                    `var " ^ id.name ^ " = ...` if it needs to change");
              if sym.skind = Name_res.Module_binding && ctx.unsafe_depth = 0
              then
                error ctx "E0400" span
                  "writing a mutable module global requires an unsafe block";
              let hrhs = checker.expr ctx env ~expected:(Some sym.sty) rhs in
              Typeck_expr.check_assignable ctx rhs.espan hrhs.ety sym.sty
                "assignment";
              invalidate_narrowing ctx env id.name;
              let hplace = checker.expr ctx env ~expected:None place in
              (env, [ one (Hir.Stmt_assign (Hir.Target_expr hplace, op, hrhs)) ])
          )
      | _ ->
          (* Mutation through a pre-narrowing alias is rejected while the
             target is narrowed (D-ERR-3). *)
          (match place.Ast.edesc with
          | Ast.Expr_unary (Ast.Deref, { Ast.edesc = Ast.Expr_name [ pid ]; _ })
            -> (
              match
                List.find_opt
                  (fun (ptr, _, _, _) -> ptr = pid.Ast.name)
                  !(ctx.aliases)
              with
              | Some (_, target, _, _) when narrowing_active ctx env target ->
                  error ctx "E0307" span
                    ("mutation through alias `" ^ pid.Ast.name ^ "` while `"
                   ^ target
                   ^ "` was already checked and is being treated as its \
                      success type here. Assign to a new variable instead of \
                      changing `" ^ target ^ "`")
              | _ -> ())
          | _ -> ());
          let hplace = checker.expr ctx env ~expected:None place in
          (* D-VAL-1/D-TYP-6: compound assignment and index assignment
             require mutable access at the binding level. Parameters carry
             the caller's mutable access for slice elements. *)
          (match place.edesc with
          | Ast.Expr_name [ id ] -> (
              match Name_res.lookup env id.name with
              | Some sym when not sym.smutable ->
                  error ctx "E0307" span
                    ("assignment to immutable binding `" ^ id.name ^ "`")
              | _ -> ())
          | Ast.Expr_index (recv, _) -> (
              let hrecv = checker.expr ctx env ~expected:None recv in
              (match hrecv.ety with
              | Hir.Ty_slice (_, true) ->
                  error ctx "E0307" span
                    "assignment through an immutable slice is not allowed"
              | Hir.Ty_str ->
                  error ctx "E0307" span
                    "assignment through a str is not allowed"
              | _ -> ());
              let rec root_name (e : Ast.expr) =
                match e.edesc with
                | Ast.Expr_name [ id ] -> Some id.name
                | Ast.Expr_index (r, _) | Ast.Expr_field (r, _) -> root_name r
                | Ast.Expr_slice (r, _, _, _) -> root_name r
                | _ -> None
              in
              match root_name recv with
              | Some name -> (
                  match Name_res.lookup env name with
                  | Some sym
                    when (not sym.smutable) && sym.skind = Name_res.Local ->
                      error ctx "E0307" span
                        ("index assignment through immutable binding `" ^ name
                       ^ "` requires a var binding")
                  | _ -> ())
              | None -> ())
          | Ast.Expr_field (recv, _) -> (
              let hrecv = checker.expr ctx env ~expected:None recv in
              match (hrecv.ety, hrecv.edesc) with
              | (Hir.Ty_pointer _ | Hir.Ty_many_pointer _), _ ->
                  (* Writing through a pointer does not rebind it. *)
                  ()
              | _, Hir.Expr_name [ name ] -> (
                  match Name_res.lookup env name with
                  | Some sym when not sym.smutable ->
                      error ctx "E0307" span
                        ("field assignment on immutable binding `" ^ name ^ "`")
                  | _ -> ())
              | _ -> ())
          | _ -> ());
          let hrhs = checker.expr ctx env ~expected:(Some hplace.ety) rhs in
          List.iter
            (invalidate_narrowing ctx env)
            (mutated_names
               {
                 Ast.bstmts =
                   [
                     {
                       Ast.sdesc = Ast.Stmt_assign (target, op, rhs);
                       sspan = span;
                       sdocs = [];
                     };
                   ];
                 bspan = span;
               });
          if op = Ast.Assign then
            Typeck_expr.check_assignable ctx rhs.espan hrhs.ety hplace.ety
              "assignment"
          else (
            if not (T.is_numeric hplace.ety || T.is_int hplace.ety) then
              error ctx "E0305" span "compound assignment needs a numeric place";
            Typeck_expr.check_assignable ctx rhs.espan hrhs.ety hplace.ety
              "compound assignment");
          (env, [ one (Hir.Stmt_assign (Hir.Target_expr hplace, op, hrhs)) ]))
