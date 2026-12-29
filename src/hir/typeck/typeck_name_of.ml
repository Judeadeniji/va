open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let last_name names = match List.rev names with name :: _ -> name | [] -> ""

let rec declaration_name (e : Ast.expr) =
  match e.Ast.edesc with
  | Ast.Expr_name path -> last_name (path_names path)
  | Ast.Expr_field (_, id) -> id.Ast.name
  | Ast.Expr_type ty -> (
      match ty.Ast.tdesc with
      | Ast.Ty_name path | Ast.Ty_applied (path, _) ->
          last_name (path_names path)
      | _ -> "")
  | Ast.Expr_call (callee, _) -> declaration_name callee
  | _ -> ""

let error_since ctx before =
  let added = List.length !(ctx.diags) - before in
  added > 0
  && List.exists
       (fun (d : Va_base.Diagnostic.t) -> d.severity = Va_base.Diagnostic.Error)
       (List.filteri (fun i _ -> i < added) !(ctx.diags))

(* Resolve a reference for validation only. The operand is unevaluated,
   so runtime restrictions (mutable globals, direct-only builtins,
   allocator vtable fields) do not apply, and checker side effects that
   model evaluation (narrowing invalidation, returns) are rolled back. *)
let check_reference ctx env e ~check_expr =
  let before = List.length !(ctx.diags) in
  let narrowing_state =
    List.map (fun (_, _, valid, _) -> (valid, !valid)) ctx.narrowing
  in
  let returns_state = !(ctx.returns) in
  let aliases_state = !(ctx.aliases) in
  let checked =
    check_expr
      {
        ctx with
        unsafe_depth = max 1 ctx.unsafe_depth;
        direct_builtin_call = true;
      }
      env ~expected:None e
  in
  List.iter (fun (valid, was) -> valid := was) narrowing_state;
  ctx.returns := returns_state;
  ctx.aliases := aliases_state;
  (checked, not (error_since ctx before))

let rec path_of_expr (e : Ast.expr) : Ast.ident list option =
  match e.Ast.edesc with
  | Ast.Expr_name path -> Some path
  | Ast.Expr_field (base, field) ->
      Option.map (fun path -> path @ [ field ]) (path_of_expr base)
  | _ -> None

let is_local_type_decl ctx name =
  List.exists (fun (n, _, _) -> n = name) ctx.decls.structs
  || List.exists (fun (n, _, _, _) -> n = name) ctx.decls.enums
  || List.mem_assoc name ctx.decls.aliases

let member_is_type ctx module_id name =
  match List.assoc_opt module_id ctx.user_modules with
  | Some members ->
      List.exists
        (fun (m : Hir.member) -> m.mem_name = name && m.mem_ty = Hir.Ty_type)
        members
  | None -> false

(* Whether a written path names a type declaration: a primitive, a local
   struct/enum/alias, a type parameter, an imported type, or a builtin
   enum type. Used to tell [Point.x] (field of a type) from [p.x]
   (field of a value). *)
let is_type_path ctx env names =
  match names with
  | [ name ] -> (
      T.primitive_of_name name <> None
      || is_local_type_decl ctx name
      || List.mem name ctx.current_comptime_params
      ||
      match Name_res.lookup env name with
      | Some sym -> sym.Name_res.sty = Hir.Ty_type
      | None -> false)
  | [ alias; name ] when List.mem alias ctx.builtin_aliases ->
      List.mem name builtin_type_names
  | [ alias; name ] when List.mem_assoc alias ctx.import_aliases ->
      let module_id = T.module_id_of_alias ctx alias in
      member_is_type ctx module_id name
      || T.struct_fields ctx names <> None
      || T.enum_variants ctx names <> None
      || T.module_member_ty module_id name = Some Hir.Ty_type
  | [ module_id; name ] ->
      member_is_type ctx module_id name
      || T.struct_fields ctx names <> None
      || T.enum_variants ctx names <> None
  | _ :: _ :: _ ->
      T.struct_fields ctx names <> None || T.enum_variants ctx names <> None
  | [] -> false

let base_type_name name =
  match String.index_opt name '$' with
  | Some i -> String.sub name 0 i
  | None -> name

let hir_base_name = function
  | Hir.Ty_named path -> Some (base_type_name (last_name path))
  | Hir.Ty_slice _ -> Some "slice"
  | Hir.Ty_str -> Some "str"
  | Hir.Ty_array _ -> Some "array"
  | _ -> None

let rec ast_base_name (ty : Ast.ty) =
  match ty.Ast.tdesc with
  | Ast.Ty_name path -> Some (base_type_name (last_name (path_names path)))
  | Ast.Ty_applied (path, _) ->
      Some (base_type_name (last_name (path_names path)))
  | Ast.Ty_pointer inner | Ast.Ty_many_pointer inner -> ast_base_name inner
  | Ast.Ty_slice _ -> Some "slice"
  | Ast.Ty_array _ -> Some "array"
  | _ -> None

let self_matches ctx recv_ty self_ty =
  T.assignable ctx recv_ty self_ty
  || self_ty = Hir.Ty_pointer recv_ty
  || recv_ty = Hir.Ty_pointer self_ty

(* A method declaration for this receiver: a surface method or field, a
   free function in this module with a matching [self], a public free
   function in an imported module, or a public generic method template
   whose [self] type has the receiver's base name. *)
let method_exists ctx env recv_ty name =
  let surface =
    T.method_ty ctx recv_ty name <> None
    ||
    match recv_ty with
    | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner ->
        T.method_ty ctx inner name <> None
    | _ -> false
  in
  let local_fn =
    let matches (sym : Name_res.symbol) =
      match sym.sty with
      | Hir.Ty_fn fn_ty -> (
          match fn_ty.Hir.params with
          | (_, self_ty, _) :: _ -> self_matches ctx recv_ty self_ty
          | [] -> false)
      | _ -> false
    in
    match Name_res.lookup_module env name with
    | Some sym when matches sym -> true
    | _ ->
        List.exists
          (fun sym ->
            sym.Name_res.svis = Hir.Pub_package
            && String.ends_with ~suffix:("_" ^ name) sym.sname
            && matches sym)
          (Name_res.module_symbols env)
  in
  let imported =
    List.exists
      (fun (_module_id, members) ->
        List.exists
          (fun (m : Hir.member) ->
            if
              m.mem_name <> name
              && not
                   (m.mem_vis = Hir.Pub_package
                   && String.ends_with ~suffix:("_" ^ name) m.mem_name)
              || (m.mem_vis <> Hir.Pub && m.mem_vis <> Hir.Pub_package)
            then false
            else
              match (m.mem_kind, m.mem_ty) with
              | Hir.Member_fn, Hir.Ty_fn fn_ty -> (
                  match fn_ty.Hir.params with
                  | (Some "self", self_ty, _) :: _ ->
                      self_matches ctx recv_ty self_ty
                  | _ -> false)
              | Hir.Member_template (item, _), _ -> (
                  match item.Ast.idesc with
                  | Ast.Item_fn f -> (
                      match
                        List.find_opt
                          (fun (p : Ast.param) ->
                            match p.pdesc with
                            | Ast.Param_name id -> id.name = "self"
                            | Ast.Param_pattern _ | Ast.Param_variadic -> false)
                          f.fsig.params
                      with
                      | Some { Ast.pty = Some self_ty; _ } ->
                          ast_base_name self_ty = hir_base_name recv_ty
                          && hir_base_name recv_ty <> None
                      | _ -> false)
                  | _ -> false)
              | _ -> false)
          members)
      ctx.user_modules
  in
  surface || local_fn || imported

(* The type of a declaration reference used as a receiver, when it can be
   known without checking the whole operand as a value expression. *)
let rec receiver_ty ctx env (e : Ast.expr) ~check_expr =
  match e.Ast.edesc with
  | Ast.Expr_name [ id ] -> (
      match Name_res.lookup env id.name with
      | Some sym -> Some sym.Name_res.sty
      | None ->
          if List.mem id.name ctx.builtin_aliases then
            Some (Hir.Ty_module "builtin")
          else if is_type_path ctx env [ id.name ] then Some Hir.Ty_type
          else None)
  | Ast.Expr_field (base, id) -> (
      match receiver_ty ctx env base ~check_expr with
      | Some (Hir.Ty_module module_name) -> (
          match
            List.find_opt
              (fun (m : Hir.member) -> m.mem_name = id.name)
              (Option.value
                 (List.assoc_opt module_name ctx.user_modules)
                 ~default:[])
          with
          | Some m -> Some m.mem_ty
          | None -> T.module_member_ty module_name id.name)
      | Some base_ty -> T.method_ty ctx base_ty id.name
      | None -> None)
  | Ast.Expr_name _ ->
      let checked, ok = check_reference ctx env e ~check_expr in
      if ok then Some checked.Hir.ety else None
  | _ -> None

let validate_type_member ctx env type_names (id : Ast.ident) span =
  let before = List.length !(ctx.diags) in
  let ty =
    T.resolve_ty ctx
      {
        Ast.tdesc =
          Ast.Ty_name
            (List.map (fun n -> { Ast.name = n; nspan = span }) type_names);
        tspan = span;
      }
  in
  if error_since ctx before || ty = Hir.Ty_invalid then false
  else
    let member_ok =
      match ty with
      | Hir.Ty_named path ->
          let field_ok =
            match T.struct_fields ctx path with
            | Some fields -> (
                match
                  List.find_opt
                    (fun (f : Hir.field) -> f.fname = id.name)
                    fields
                with
                | Some f ->
                    T.check_field_vis ctx path f id.nspan;
                    not (error_since ctx before)
                | None -> false)
            | None -> false
          in
          let variant_ok =
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.exists
                  (fun (v : Hir.variant) -> v.vname = id.name)
                  variants
            | None -> (
                match Hir.builtin_variant_names path with
                | Some names -> List.mem id.name names
                | None -> false)
          in
          field_ok || variant_ok || method_exists ctx env ty id.name
      | Hir.Ty_record fields ->
          List.exists (fun (n, _, _) -> n = id.name) fields
          || method_exists ctx env ty id.name
      | _ -> method_exists ctx env ty id.name
    in
    if member_ok then true
    else (
      error ctx "E0203" id.nspan
        ("type " ^ Hir_pp.ty_to_string ty
       ^ " has no field, variant, or method `" ^ id.name
       ^ "`. Check the spelling against the declaration");
      false)

let validate_name ctx env path span ~check_expr =
  let names = path_names path in
  match names with
  | [ name ] ->
      (match List.assoc_opt name ctx.deprecated with
      | Some msg when not (List.mem "deprecated" ctx.allowed_warnings) ->
          warn ctx "W0002" span
            ("`" ^ name ^ "` is deprecated: " ^ msg
           ^ ". It still works, but new code should not use it")
      | _ -> ());
      if
        T.primitive_of_name name <> None
        || is_local_type_decl ctx name
        || List.mem name ctx.current_comptime_params
        || List.mem name ctx.builtin_aliases
        || List.mem name [ "panic"; "assert"; "debug_assert" ]
        || Name_res.lookup env name <> None
      then true
      else if T.is_unimported_stdlib ctx name then (
        T.error_unimported_stdlib ctx span name;
        false)
      else (
        error ctx "E0200" span
          ("`" ^ name ^ "` is not defined here" ^ suggestion env name);
        false)
  | _ ->
      if is_type_path ctx env names then true
      else
        let init = List.filteri (fun i _ -> i < List.length names - 1) names in
        if is_type_path ctx env init then
          validate_type_member ctx env init
            (match List.rev path with id :: _ -> id | [] -> List.hd path)
            span
        else
          let checked, ok =
            check_reference ctx env
              { Ast.edesc = Ast.Expr_name path; espan = span }
              ~check_expr
          in
          ok && checked.Hir.ety <> Hir.Ty_invalid

let validate_field ctx env base (id : Ast.ident) span ~check_expr =
  let segments =
    path_of_expr { Ast.edesc = Ast.Expr_field (base, id); espan = span }
  in
  match segments with
  | Some path
    when is_type_path ctx env
           (List.filteri
              (fun i _ -> i < List.length path - 1)
              (path_names path)) ->
      validate_type_member ctx env
        (List.filteri (fun i _ -> i < List.length path - 1) (path_names path))
        id span
  | _ -> (
      match receiver_ty ctx env base ~check_expr with
      | Some (Hir.Ty_named path as recv_ty)
        when match T.struct_fields ctx path with
             | Some fields ->
                 List.exists (fun (f : Hir.field) -> f.fname = id.name) fields
             | None -> false ->
          let before = List.length !(ctx.diags) in
          (match T.struct_fields ctx path with
          | Some fields ->
              let f =
                List.find (fun (f : Hir.field) -> f.fname = id.name) fields
              in
              T.check_field_vis ctx path f id.nspan
          | None -> ());
          ignore recv_ty;
          not (error_since ctx before)
      | Some recv_ty when method_exists ctx env recv_ty id.name -> true
      | _ ->
          let checked, ok =
            check_reference ctx env
              { Ast.edesc = Ast.Expr_field (base, id); espan = span }
              ~check_expr
          in
          ok && checked.Hir.ety <> Hir.Ty_invalid)

let validate_type ctx env (ty : Ast.ty) =
  match ty.Ast.tdesc with
  | Ast.Ty_name path ->
      let names = path_names path in
      if is_type_path ctx env names then true
      else
        let before = List.length !(ctx.diags) in
        let resolved = T.resolve_ty ctx ty in
        (not (error_since ctx before)) && resolved <> Hir.Ty_invalid
  | Ast.Ty_applied _ ->
      let before = List.length !(ctx.diags) in
      let resolved = T.resolve_ty ctx ty in
      (not (error_since ctx before)) && resolved <> Hir.Ty_invalid
  | Ast.Ty_error -> true
  | _ ->
      error ctx "E0318" ty.tspan
        "@name_of takes a named declaration, and that type has no name. Bind \
         it first, for example `type Handler = fn(x: i32): i32`, then write \
         `@name_of(Handler)`";
      false

let reject ctx (e : Ast.expr) =
  let message =
    match e.Ast.edesc with
    | Ast.Expr_call (callee, _) ->
        let name = declaration_name callee in
        "@name_of does not call its operand. Write the declaration name \
         without parentheses"
        ^ (if name = "" then "" else ", for example `@name_of(" ^ name ^ ")`")
        ^ ". The one call form it accepts is a generic type, for example \
           `@name_of(List(i32))` where `List` is a type function returning \
           `type`"
    | Ast.Expr_literal _ ->
        "@name_of takes a declaration name, not a literal. For example \
         `@name_of(Point)`, `@name_of(Point.x)`, or `@name_of(count)`"
    | Ast.Expr_closure _ ->
        "@name_of takes a declaration name, and a closure is anonymous. Bind \
         it first, for example `const handler = fn(x: i32): i32 { return x }`, \
         then write `@name_of(handler)`"
    | Ast.Expr_intrinsic (id, _) when id.name = "import" ->
        "@name_of takes a declaration name. Bind the import first, for example \
         `const fmt = @import(\"fmt\")`, then write `@name_of(fmt)`"
    | Ast.Expr_dot_shorthand id ->
        "@name_of takes a declaration name. Write the full variant path, for \
         example `@name_of(Color." ^ id.name ^ ")`"
    | Ast.Expr_record (Some path, _) ->
        "@name_of takes a declaration name, not a value. Write `@name_of("
        ^ last_name (path_names path)
        ^ ")` for the type"
    | _ ->
        "@name_of takes a declaration name (type, function, const, field, \
         variant, method, or binding), for example `@name_of(Point)` or \
         `@name_of(Point.x)`. It does not evaluate its operand"
  in
  error ctx "E0318" e.espan message;
  false

let validate ctx env (e : Ast.expr) ~check_expr =
  match e.Ast.edesc with
  | Ast.Expr_name path -> validate_name ctx env path e.espan ~check_expr
  | Ast.Expr_field (base, id) ->
      validate_field ctx env base id e.espan ~check_expr
  | Ast.Expr_type ty -> validate_type ctx env ty
  | _ -> reject ctx e

let decl_name ctx env args span ~check_expr =
  match args with
  | [ arg ] ->
      if validate ctx env arg ~check_expr then
        match declaration_name arg with "" -> None | name -> Some name
      else None
  | _ ->
      error ctx "E0318" span
        (Printf.sprintf "@name_of takes 1 argument(s), got %d"
           (List.length args));
      None
