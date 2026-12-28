open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let rec check_name ctx env path span =
  let names = path_names path in
  match names with
  | [ name ] -> (
      List.iter
        (fun (ptr, target, _, _) ->
          if ptr = name then invalidate_narrowing ctx env target)
        !(ctx.aliases);
      match narrowing_ty ctx env name with
      | Some ty -> mk ty (Hir.Expr_name names) span
      | None -> (
          match Name_res.lookup env name with
          | Some sym ->
              if
                sym.Name_res.skind = Name_res.Module_binding
                && sym.smutable && ctx.unsafe_depth = 0
              then
                error ctx "E0400" span
                  ("accessing mutable module global `" ^ name
                 ^ "` requires an unsafe block (D-SAF-12)");
              mk sym.sty (Hir.Expr_name names) span
          | None ->
              if List.mem name ctx.builtin_aliases || name = "builtin" then
                mk (Hir.Ty_module "builtin") (Hir.Expr_name names) span
              else if T.is_stdlib_module name then
                mk (Hir.Ty_module name) (Hir.Expr_name names) span
              else if name = "panic" then
                mk
                  (Hir.Ty_fn
                     {
                       Hir.params = [ (Some "msg", Hir.Ty_str, false) ];
                       ret = Hir.Ty_never;
                       variadic = false;
                     })
                  (Hir.Expr_name names) span
              else if name = "assert" || name = "debug_assert" then
                mk
                  (Hir.Ty_fn
                     {
                       Hir.params =
                         [
                           (Some "cond", Hir.Ty_bool, false);
                           (Some "msg", Hir.Ty_str, false);
                         ];
                       ret = Hir.Ty_void;
                       variadic = false;
                     })
                  (Hir.Expr_name names) span
              else if
                List.exists (fun (n, _, _) -> n = name) ctx.decls.structs
                || List.exists (fun (n, _, _, _) -> n = name) ctx.decls.enums
                || List.mem_assoc name ctx.decls.aliases
              then mk Hir.Ty_type (Hir.Expr_name names) span
              else (
                error ctx "E0200" span ("unresolved name `" ^ name ^ "`");
                mk Hir.Ty_invalid (Hir.Expr_name names) span)))
  | head :: _ -> (
      (* Fold field access over the head, or resolve a qualified path. *)
      match Name_res.lookup env head with
      | Some sym -> (
          match sym.sty with
          | Hir.Ty_module module_name ->
              check_module_path ctx module_name (List.tl names) names span
          | _ ->
              let recv =
                mk sym.sty (Hir.Expr_name [ head ]) (List.hd path).nspan
              in
              List.fold_left
                (fun acc id -> field_of ctx acc id span)
                recv (List.tl path))
      | None -> (
          if List.mem head ctx.builtin_aliases || head = "builtin" then
            check_module_path ctx "builtin" (List.tl names) names span
          else if T.is_stdlib_module head then
            check_module_path ctx head (List.tl names) names span
          else
            match names with
            | [ type_name; variant ] -> (
                match T.enum_variants ctx [ type_name ] with
                | Some (_, variants) -> (
                    match
                      List.find_opt (fun v -> v.Hir.vname = variant) variants
                    with
                    | Some v ->
                        let ty =
                          if v.Hir.vpayload = [] then Hir.Ty_named [ type_name ]
                          else
                            Hir.Ty_fn
                              {
                                Hir.params =
                                  List.map
                                    (fun f ->
                                      (Some f.Hir.fname, f.Hir.fty, false))
                                    v.Hir.vpayload;
                                ret = Hir.Ty_named [ type_name ];
                                variadic = false;
                              }
                        in
                        mk ty (Hir.Expr_name names) span
                    | None ->
                        error ctx "E0203" span
                          ("`" ^ variant ^ "` is not a variant of " ^ type_name);
                        mk Hir.Ty_invalid (Hir.Expr_name names) span)
                | None ->
                    error ctx "E0200" span
                      ("unresolved name `" ^ String.concat "." names ^ "`");
                    mk Hir.Ty_invalid (Hir.Expr_name names) span)
            | _ ->
                error ctx "E0200" span
                  ("unresolved name `" ^ String.concat "." names ^ "`");
                mk Hir.Ty_invalid (Hir.Expr_name names) span))
  | [] -> invalid span

and check_module_path ctx module_name rest names span =
  match rest with
  | [ member ] -> (
      match List.assoc_opt module_name ctx.user_modules with
      | Some members -> (
          match List.find_opt (fun (n, _, _) -> n = member) members with
          | Some (_, ty, Hir.Pub) | Some (_, ty, Hir.Pub_package) ->
              mk ty (Hir.Expr_name [ module_name; member ]) span
          | Some _ ->
              error ctx "E0202" span
                ("member `" ^ member ^ "` of module `" ^ module_name
               ^ "` is private");
              mk Hir.Ty_invalid (Hir.Expr_name names) span
          | None ->
              error ctx "E0202" span
                ("module `" ^ module_name ^ "` has no member `" ^ member ^ "`");
              mk Hir.Ty_invalid (Hir.Expr_name names) span)
      | None -> (
          match T.module_member_ty module_name member with
          | Some ty -> mk ty (Hir.Expr_name names) span
          | None ->
              error ctx "E0202" span
                ("module `" ^ module_name ^ "` has no member `" ^ member
               ^ "` in the known stdlib surface");
              mk Hir.Ty_invalid (Hir.Expr_name names) span))
  | [ "os"; "is_unix" ] when module_name = "builtin" ->
      mk
        (Hir.Ty_fn { Hir.params = []; ret = Hir.Ty_bool; variadic = false })
        (Hir.Expr_name names) span
  | _ ->
      error ctx "E0202" span
        ("unknown module path `" ^ String.concat "." names ^ "`");
      mk Hir.Ty_invalid (Hir.Expr_name names) span

and field_of ctx (recv : Hir.expr) (id : Ast.ident) span =
  let ty =
    match recv.ety with
    | Hir.Ty_module module_name -> (
        match List.assoc_opt module_name ctx.user_modules with
        | Some members -> (
            match List.find_opt (fun (n, _, _) -> n = id.name) members with
            | Some (_, t, Hir.Pub) | Some (_, t, Hir.Pub_package) -> t
            | Some _ ->
                error ctx "E0202" span
                  ("member `" ^ id.name ^ "` of module `" ^ module_name
                 ^ "` is private");
                Hir.Ty_invalid
            | None ->
                error ctx "E0202" span
                  ("module `" ^ module_name ^ "` has no member `" ^ id.name
                 ^ "`");
                Hir.Ty_invalid)
        | None -> (
            match T.module_member_ty module_name id.name with
            | Some t -> t
            | None ->
                error ctx "E0202" span
                  ("module `" ^ module_name ^ "` has no member `" ^ id.name
                 ^ "`");
                Hir.Ty_invalid))
    | Hir.Ty_named path -> (
        (* Granular field visibility: imported struct fields are private
           unless pub (user ruling 2026-12-28). *)
        (match path with
        | [ sname ] -> (
            match List.assoc_opt sname ctx.imported_structs with
            | Some fields -> (
                match
                  List.find_opt
                    (fun (f : Hir.field) -> f.fname = id.name)
                    fields
                with
                | Some { Hir.fvis = Hir.Private; _ } ->
                    error ctx "E0202" span
                      ("field `" ^ id.name ^ "` of struct `" ^ sname
                     ^ "` is private")
                | _ -> ())
            | None -> ())
        | _ -> ());
        match T.method_ty ctx recv.ety id.name with
        | Some t -> t
        | None -> (
            match T.enum_variants ctx path with
            | Some (_, variants)
              when List.exists (fun v -> v.Hir.vname = id.name) variants ->
                recv.ety
            | _ ->
                error ctx "E0203" span
                  ("type "
                  ^ Hir_pp.ty_to_string recv.ety
                  ^ " has no field `" ^ id.name ^ "`");
                Hir.Ty_invalid))
    | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> (
        match T.method_ty ctx inner id.name with
        | Some t -> t
        | None ->
            error ctx "E0203" span
              ("type "
              ^ Hir_pp.ty_to_string recv.ety
              ^ " has no field `" ^ id.name ^ "`");
            Hir.Ty_invalid)
    | t -> (
        match T.method_ty ctx t id.name with
        | Some ty -> ty
        | None ->
            error ctx "E0203" span
              ("type " ^ Hir_pp.ty_to_string t ^ " has no field `" ^ id.name
             ^ "`");
            Hir.Ty_invalid)
  in
  mk ty (Hir.Expr_field (recv, id.name)) span

and check_field ctx env (recv : Ast.expr) (id : Ast.ident) span ~check_expr =
  (* Qualified enum variant / module member written with dots parses as
     field access over a name; route those through name resolution. *)
  match recv.Ast.edesc with
  | Ast.Expr_name path -> (
      let names = path_names path @ [ id.name ] in
      let head = List.hd names in
      if
        Name_res.lookup env head = None
        && (T.is_stdlib_module head
           || List.mem head ctx.builtin_aliases
           || head = "builtin"
           || T.enum_variants ctx [ head ] <> None)
      then check_name ctx env (path @ [ id ]) span
      else
        let hrecv = check_expr ctx env ~expected:None recv in
        let hf = field_of ctx hrecv id span in
        match path with
        | [ root ] -> (
            match Name_res.lookup env root.Ast.name with
            | Some sym -> (
                match
                  List.find_opt
                    (fun (n, _, valid, bspan) ->
                      n = root.Ast.name ^ "." ^ id.name
                      && !valid && bspan = sym.Name_res.sspan)
                    ctx.narrowing
                with
                | Some (_, ty, _, _) -> { hf with Hir.ety = ty }
                | None -> hf)
            | None -> hf)
        | _ -> hf)
  | _ ->
      let hrecv = check_expr ctx env ~expected:None recv in
      field_of ctx hrecv id span
