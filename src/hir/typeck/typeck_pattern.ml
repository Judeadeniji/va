open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let define_local_kind ctx env name ty mutable_ decl span =
  check_import_shadow ctx name span;
  (* A fresh binding shadows any narrowed outer binding of the same name. *)
  let env', dup =
    Name_res.define env
      {
        Name_res.sname = name;
        sty = ty;
        smutable = mutable_;
        skind = Name_res.Local;
        sdecl = decl;
        svis = Hir.Private;
        sspan = span;
      }
  in
  if dup then
    error ctx "E0201" span ("redeclaration of `" ^ name ^ "` in the same scope");
  env'

let define_local ctx env name ty mutable_ span =
  define_local_kind ctx env name ty mutable_ Name_res.Decl_pattern span

let rec check_pattern_kind checker ctx env ty mutable_ decl (pat : Ast.pattern)
    =
  let span = pat.pat_span in
  let mk_pat pdesc = { Hir.pty = ty; pdesc; pspan = span } in
  match pat.pat_desc with
  | Ast.Pat_wildcard -> (env, mk_pat Hir.Pat_wildcard)
  | Ast.Pat_name id ->
      (* A name matching an enum variant in switch position is handled by
         Pat_path; here it always binds (D-VAL-8 irrefutable bindings). *)
      ( define_local_kind ctx env id.name ty mutable_ decl id.nspan,
        mk_pat (Hir.Pat_name id.name) )
  | Ast.Pat_tuple pats -> (
      match ty with
      | Hir.Ty_tuple elems when List.length elems = List.length pats ->
          let env', hpats =
            List.fold_left2
              (fun (env, acc) elem p ->
                let env', hp =
                  check_pattern_kind checker ctx env elem mutable_ decl p
                in
                (env', hp :: acc))
              (env, []) elems pats
          in
          (env', mk_pat (Hir.Pat_tuple (List.rev hpats)))
      | _ ->
          error ctx "E0316" span
            ("tuple pattern against non-tuple type " ^ Hir_pp.ty_to_string ty);
          (env, mk_pat Hir.Pat_invalid))
  | Ast.Pat_record (path, fields) -> (
      (match path with
      | head :: _ when T.is_unimported_stdlib ctx head.Ast.name ->
          T.error_unimported_stdlib ctx span head.Ast.name
      | _ -> ());
      let names =
        let written = List.map (fun (id : Ast.ident) -> id.name) path in
        Option.value
          (T.resolve_named_path_checked ctx span written)
          ~default:written
      in
      (* Field visibility follows the scrutinee type's defining module,
         not how the pattern spelled the struct name. *)
      let owner_path = match ty with Hir.Ty_named p -> p | _ -> names in
      match T.struct_fields ctx names with
      | Some declared ->
          let env', hfields =
            List.fold_left
              (fun (env, acc) (id, sub) ->
                match
                  List.find_opt (fun f -> f.Hir.fname = id.Ast.name) declared
                with
                | Some field ->
                    T.check_field_vis ctx owner_path field id.nspan;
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
                      check_pattern_kind checker ctx env field.Hir.fty mutable_
                        decl sub_pat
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
      (match path with
      | head :: _ :: _ when T.is_unimported_stdlib ctx head.Ast.name ->
          T.error_unimported_stdlib ctx span head.Ast.name
      | _ -> ());
      let names = List.map (fun (id : Ast.ident) -> id.name) path in
      match List.rev names with
      | variant :: _ ->
          let enum_path =
            match names with
            | [ _ ] -> ( match ty with Hir.Ty_named p -> p | _ -> names)
            | _ ->
                let written = List.rev (List.tl (List.rev names)) in
                Option.value
                  (T.resolve_named_path_checked ctx span written)
                  ~default:written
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
                | [ (("Os" | "Arch" | "Abi" | "Endian" | "Optimize") as name) ]
                  ->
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
          (env', mk_pat (Hir.Pat_path (enum_path @ [ variant ])))
      | [] -> (env, mk_pat Hir.Pat_invalid))
  | Ast.Pat_type member_ast ->
      let member = T.resolve_ty ctx member_ast in
      let is_member =
        match ty with
        | Hir.Ty_union members -> List.exists (T.ty_equal member) members
        | Hir.Ty_error_union (success, set) ->
            T.ty_equal member success
            || List.exists
                 (fun path -> T.ty_equal member (Hir.Ty_named path))
                 set
            || member = Hir.Ty_error
        | Hir.Ty_optional inner ->
            T.ty_equal member inner || member = Hir.Ty_null
        | _ -> false
      in
      if not is_member then
        error ctx "E0316" span
          ("type pattern `" ^ Hir_pp.ty_to_string member
         ^ "` is not a member of " ^ Hir_pp.ty_to_string ty
         ^ ". A type pattern must name one member of the union, for example \
            `case i32` on an `i32 | str` value");
      (env, { Hir.pty = member; pdesc = Hir.Pat_type member; pspan = span })
  | Ast.Pat_invalid -> (env, mk_pat Hir.Pat_invalid)

let check_pattern checker ctx env ty mutable_ pat =
  check_pattern_kind checker ctx env ty mutable_ Name_res.Decl_pattern pat
