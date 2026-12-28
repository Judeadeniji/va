open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let narrowing_of ctx env cond =
  (* @is_error(name) narrowing (D-ERR-3) and ?T capture handled by caller. *)
  match cond.Ast.edesc with
  | Ast.Expr_intrinsic
      ({ Ast.name = "is_error"; _ }, [ { Ast.edesc = Ast.Expr_name [ id ]; _ } ])
    -> (
      match Name_res.lookup env id.name with
      | Some sym -> (
          match sym.sty with
          | Hir.Ty_error_union (success, set) ->
              let err_ty =
                match set with
                | [ single ] -> Hir.Ty_named single
                | _ -> Hir.Ty_error
              in
              Some (id.name, err_ty, success)
          | _ -> None)
      | None -> None)
  | _ -> None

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
          "optional condition needs a capture: if (x) |value| (D-TYP-9)";
        (None, false)
    | None, t ->
        if t <> Hir.Ty_invalid then
          error ctx "E0304" ife.if_cond.espan
            ("if condition must be bool, found " ^ Hir_pp.ty_to_string t
           ^ " (D-CTL-1)");
        (None, false)
  in
  ignore cond_ok;
  let then_env =
    match (ife.if_capture, capture_ty) with
    | Some id, Some ty ->
        fst
          (Name_res.define (Name_res.push_scope env)
             {
               Name_res.sname = id.name;
               sty = ty;
               smutable = false;
               skind = Name_res.Local;
               svis = Hir.Private;
               sspan = id.nspan;
             })
    | _ -> env
  in
  let then_ctx, else_ctx =
    match narrowing_of ctx env ife.if_cond with
    | Some (name, err_ty, success) ->
        ( { ctx with narrowing = (name, err_ty) :: ctx.narrowing },
          { ctx with narrowing = (name, success) :: ctx.narrowing } )
    | None -> (ctx, ctx)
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
       (hcond, Option.map (fun id -> id.Ast.name) ife.if_capture, hthen, helse))
    span

let check_switch checker ctx env ~expected scrut arms span ~check_expr =
  let hscrut : Hir.expr = check_expr ctx env ~expected:None scrut in
  let seen_variants = ref [] in
  let has_catchall = ref false in
  let harms =
    List.map
      (fun (arm : Ast.arm) ->
        let arm_env, hpat, payload =
          match arm.arm_pat with
          | None ->
              has_catchall := true;
              (env, None, [])
          | Some pat ->
              let env', hpat = checker.pattern ctx env hscrut.ety false pat in
              (match pat.pat_desc with
              | Ast.Pat_path path ->
                  let names = path_names path in
                  let variant = List.hd (List.rev names) in
                  if List.mem variant !seen_variants then
                    error ctx "E0316" arm.arm_span
                      ("duplicate switch arm for `" ^ variant ^ "` (D-CTL-2)");
                  seen_variants := variant :: !seen_variants
              | Ast.Pat_wildcard -> has_catchall := true
              | _ -> ());
              let payload_fields =
                match pat.pat_desc with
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
                  "switch payload bindings do not match the variant \
                   payload                    (D-CTL-2)";
              let payload =
                List.mapi
                  (fun i id ->
                    let ty =
                      match List.nth_opt payload_fields i with
                      | Some field -> field.Hir.fty
                      | None -> Hir.Ty_invalid
                    in
                    (id.Ast.name, ty))
                  arm.arm_payload
              in
              let arm_env =
                List.fold_left2
                  (fun env id (_, ty) ->
                    let env', duplicate =
                      Name_res.define env
                        {
                          Name_res.sname = id.Ast.name;
                          sty = ty;
                          smutable = false;
                          skind = Name_res.Local;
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
        let hguard =
          Option.map
            (fun (g : Ast.expr) ->
              let hg : Hir.expr =
                check_expr ctx arm_env ~expected:(Some Hir.Ty_bool) g
              in
              if hg.ety <> Hir.Ty_bool && hg.ety <> Hir.Ty_invalid then
                error ctx "E0304" g.espan "switch guard must be bool";
              hg)
            arm.arm_guard
        in
        let hbody = checker.block ctx arm_env ~expected arm.arm_body in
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
              ^ " (D-CTL-2)")
      | None -> ())
  | Hir.Ty_bool ->
      if (not !has_catchall) && List.length arms < 2 then
        error ctx "E0316" span "non-exhaustive switch over bool (D-CTL-2)"
  | Hir.Ty_error ->
      if not !has_catchall then
        error ctx "E0316" span
          "switch over universal error needs an else arm (D-ERR-3)"
  | _ ->
      if not !has_catchall then
        error ctx "E0316" span
          "switch needs an else arm for non-enum scrutinee (D-CTL-2)");
  let ty =
    match harms with
    | [] -> Hir.Ty_void
    | first :: rest ->
        List.fold_left
          (fun acc (arm : Hir.arm) ->
            match T.unify ctx acc arm.abody.Hir.bty with
            | Some t -> t
            | None ->
                error ctx "E0300" arm.aspan
                  "switch arms have different types (D-CTL-2)";
                acc)
          first.abody.Hir.bty rest
  in
  mk ty (Hir.Expr_switch (hscrut, harms)) span

let check_while checker ctx env label (cond : Ast.expr) capture
    (body : Ast.block) span ~check_expr =
  let hcond : Hir.expr = check_expr ctx env ~expected:(Some Hir.Ty_bool) cond in
  let body_env =
    match (capture, hcond.ety) with
    | Some id, Hir.Ty_optional inner ->
        fst
          (Name_res.define (Name_res.push_scope env)
             {
               Name_res.sname = id.Ast.name;
               sty = inner;
               smutable = false;
               skind = Name_res.Local;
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
  let ctx' = { ctx with loops = (label, break_ty) :: ctx.loops } in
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
    List.map
      (fun (p : Ast.param) ->
        let hp = T.resolve_param ctx p in
        (Option.value hp.Hir.pname ~default:"_", hp.Hir.pty))
      sig_.params
  in
  let body_env =
    List.fold_left
      (fun env (name, ty) ->
        fst
          (Name_res.define env
             {
               Name_res.sname = name;
               sty = ty;
               smutable = false;
               skind = Name_res.Param;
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
  let ctx' = { ctx with ret_ty = ret_expected; loops = [] } in
  let hbody = checker.block ctx' body_env ~expected:ret_expected body in
  let ret =
    match ret_expected with
    | Some t ->
        check_assignable ctx body.bspan hbody.Hir.bty t "closure body";
        t
    | None -> hbody.Hir.bty
  in
  let closure_ty = { fn_ty with Hir.ret } in
  mk (Hir.Ty_fn closure_ty) (Hir.Expr_closure (closure_ty, params, hbody)) span
