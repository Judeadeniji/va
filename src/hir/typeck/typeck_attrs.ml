open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let attr_string_arg (attr : Ast.attribute) =
  match attr.aargs with
  | [ { Ast.edesc = Ast.Expr_literal lit; _ } ] ->
      Typeck_fmt.decode_string_literal lit.ltext
  | _ -> None

let attr_int_arg (attr : Ast.attribute) =
  match attr.aargs with
  | [ { Ast.edesc = Ast.Expr_literal lit; _ } ] ->
      int_of_string_opt (String.trim lit.ltext)
  | _ -> None

let attr_name_arg (attr : Ast.attribute) =
  match attr.aargs with
  | [ { Ast.edesc = Ast.Expr_name [ id ]; _ } ] -> Some id.name
  | [ { Ast.edesc = Ast.Expr_type { Ast.tdesc = Ast.Ty_name [ id ]; _ }; _ } ]
    ->
      Some id.name
  | _ -> None

let attr_name_args (attr : Ast.attribute) =
  List.filter_map
    (fun (a : Ast.expr) ->
      match a.edesc with
      | Ast.Expr_name [ id ] -> Some (id.name, a.espan)
      | Ast.Expr_type { Ast.tdesc = Ast.Ty_name [ id ]; _ } ->
          Some (id.name, a.espan)
      (* [unreachable] is a keyword expression, and also a family. *)
      | Ast.Expr_unreachable -> Some ("unreachable", a.espan)
      | _ -> None)
    attr.aargs

let validate_attributes ctx ~position (attrs : Ast.attribute list) =
  let seen = ref [] in
  List.iter
    (fun (attr : Ast.attribute) ->
      let name = attr.aname.name in
      if List.mem name !seen then
        error ctx "E0300" attr.aspan ("duplicate attribute #[" ^ name ^ "]")
      else seen := name :: !seen;
      let bad_args msg = error ctx "E0300" attr.aspan msg in
      let misplaced () =
        error ctx "E0300" attr.aspan
          ("attribute #[" ^ name ^ "] is not allowed on " ^ position)
      in
      let unimplemented () =
        error ctx "E0300" attr.aspan
          ("attribute #[" ^ name
         ^ "] is recognized but not yet implemented; refusing to ignore it")
      in
      match (position, name) with
      | ( ("struct" | "enum" | "fn" | "type alias" | "binding" | "test" | "item"),
          "must_consume" ) ->
          (* Shape and finisher checks need the whole module; they run
             in Typeck_must_consume after items are checked. *)
          ()
      | _, "must_consume" ->
          error ctx "E0523" attr.aspan
            ("#[must_consume] is not allowed on " ^ position
           ^ ": declare it on a struct, an enum, or a type function returning \
              one")
      | _ when attr.anamed <> [] ->
          bad_args
            ("attribute #[" ^ name
           ^ "] does not take named arguments like `key = value`")
      | "struct", "synchronized" ->
          if attr.aargs <> [] then bad_args "#[synchronized] takes no arguments"
          else if not (T.is_stdlib_module ctx.module_name) then
            error ctx "E0300" attr.aspan
              "#[synchronized] is only allowed on standard library types in \
               this version: a user type cannot claim internally synchronized \
               thread transfer yet. Share through a standard library \
               synchronized type, or keep the value in one thread"
      | "struct", ("packed" | "c") ->
          if attr.aargs <> [] then
            bad_args ("#[" ^ name ^ "] takes no arguments")
      | "struct", "align" -> (
          match attr_int_arg attr with
          | Some n when n > 0 && n land (n - 1) = 0 && n <= 4096 -> ()
          | _ -> bad_args "#[align(N)] requires a power-of-two N in 1..4096")
      | "field", "align" -> unimplemented ()
      | "enum", "repr" -> unimplemented ()
      | "fn", "inline" -> (
          match attr.aargs with
          | [] -> ()
          | _ -> (
              match attr_name_arg attr with
              | Some ("always" | "never") -> ()
              | _ -> bad_args "#[inline] takes always or never"))
      | "fn", "narrows" -> (
          match attr.aargs with
          | [ { Ast.edesc = Ast.Expr_name [ _ ]; _ }; _ ] -> ()
          | _ ->
              bad_args
                "#[narrows(param, Type)] takes a parameter name and the type \
                 it narrows to, for example #[narrows(x, i32)]")
      | "fn", "cold" ->
          if attr.aargs <> [] then bad_args "#[cold] takes no arguments"
      | "fn", "callconv" -> (
          match attr_string_arg attr with
          | Some conv ->
              let arch = ctx.target.Va_base.Target.arch in
              let os = ctx.target.Va_base.Target.os in
              let ok =
                match conv with
                | "sysv64" ->
                    arch = Va_base.Target.X86_64 && os <> Va_base.Target.Windows
                | "win64" -> arch = Va_base.Target.X86_64
                | "stdcall" | "fastcall" | "cdecl" -> arch = Va_base.Target.X86
                | "naked" -> true
                | _ -> false
              in
              if not ok then
                error ctx "E0300" attr.aspan
                  ("unsupported #[callconv(\"" ^ conv ^ "\")] on this target")
          | None -> bad_args "#[callconv] takes one string argument")
      | "fn", "link" -> (
          match attr_string_arg attr with
          | Some lib when lib <> "" -> ()
          | _ -> bad_args "#[link] takes one non-empty string argument")
      | "fn", ("blocking" | "naked" | "interrupt" | "no_rt") -> unimplemented ()
      | "fn", "max_stack" -> unimplemented ()
      | _, "deprecated" -> (
          match attr_string_arg attr with
          | Some _ -> ()
          | None -> bad_args "#[deprecated] takes one string argument")
      | _, "allow" ->
          let names = attr_name_args attr in
          if names = [] || List.length names <> List.length attr.aargs then
            bad_args
              "#[allow] takes warning family names, for example                \
               #[allow(unused)] or #[allow(unused, shadow)]"
          else
            List.iter
              (fun (name, span) ->
                if not (Va_base.Lint_family.is_known_name name) then
                  error ctx "E0323" span
                    ("unknown lint family `" ^ name
                   ^ "` in #[allow(...)]; known families are: "
                    ^ String.concat ", " Va_base.Lint_family.names))
              names
      | "binding", "thread_local" -> unimplemented ()
      | "test", "tag" -> (
          match attr_string_arg attr with
          | Some _ -> ()
          | None -> bad_args "#[tag] takes one string argument")
      | ( _,
          ( "packed" | "c" | "align" | "inline" | "cold" | "callconv" | "link"
          | "blocking" | "naked" | "interrupt" | "no_rt" | "max_stack"
          | "thread_local" | "tag" | "repr" | "shared" | "cfg" | "name"
          | "synchronized" | "narrows" ) ) ->
          misplaced ()
      | _ ->
          error ctx "E0300" attr.aspan
            ("unknown attribute #[" ^ name ^ "] on " ^ position))
    attrs

let layout_of_attrs (attrs : Ast.attribute list) : Hir.layout =
  List.fold_left
    (fun (acc : Hir.layout) (attr : Ast.attribute) ->
      match attr.aname.name with
      | "packed" -> { acc with Hir.lpacked = true }
      | "c" -> { acc with Hir.lc = true }
      | "align" -> { acc with Hir.lalign = attr_int_arg attr }
      | _ -> acc)
    { Hir.lpacked = false; lalign = None; lc = false }
    attrs

let link_libs_of_attrs (attrs : Ast.attribute list) =
  List.filter_map
    (fun (attr : Ast.attribute) ->
      if attr.aname.name = "link" then attr_string_arg attr else None)
    attrs

let rec c_representable ctx seen ty =
  match ty with
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_error ->
      true
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ -> true
  | Hir.Ty_optional
      ( Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
      | Hir.Ty_fn _ ) ->
      true
  | Hir.Ty_array (Some _, elem) -> c_representable ctx seen elem
  | Hir.Ty_tuple elems -> List.for_all (c_representable ctx seen) elems
  | Hir.Ty_record fields ->
      List.for_all
        (fun (_, t, opt) -> (not opt) && c_representable ctx seen t)
        fields
  | Hir.Ty_named path -> (
      let name = match List.rev path with n :: _ -> n | [] -> "" in
      if List.mem name seen then true
      else
        match T.struct_fields ctx path with
        | Some fields ->
            List.for_all
              (fun (f : Hir.field) ->
                (not f.Hir.foptional)
                && c_representable ctx (name :: seen) f.Hir.fty)
              fields
        | None -> (
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.for_all
                  (fun (v : Hir.variant) -> v.Hir.vpayload = [])
                  variants
            | None -> true))
  | Hir.Ty_fn _ -> true
  | Hir.Ty_str | Hir.Ty_slice _ | Hir.Ty_vec _
  | Hir.Ty_array (None, _)
  | Hir.Ty_range _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_join_handle _ | Hir.Ty_optional _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

(* Attribute validation (Q-SYN-4): every #[...] must be known for its
   position and well-formed; unknown or misplaced attributes are errors,
   never silently ignored. Known-but-unimplemented attributes also error
   until their semantics land, except documented optimization hints. *)

(* The first vector type reachable inside [ty] without crossing a
   pointer, if any. Vectors are not C types, so a vector parameter,
   return, or exported signature is rejected wherever it hides: in
   a struct field, an array, a tuple, an optional, a union, an enum
   payload, or a callback signature. A pointer to a vector is fine:
   that is exactly the fix the diagnostic names. *)
let rec vec_in_type ctx seen ty =
  match ty with
  | Hir.Ty_vec _ -> Some ty
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ -> None
  | Hir.Ty_optional inner
  | Hir.Ty_array (_, inner)
  | Hir.Ty_slice (inner, _)
  | Hir.Ty_range inner
  | Hir.Ty_join_handle inner ->
      vec_in_type ctx seen inner
  | Hir.Ty_tuple elems | Hir.Ty_union elems ->
      List.find_map (vec_in_type ctx seen) elems
  | Hir.Ty_record fields ->
      List.find_map (fun (_, t, _) -> vec_in_type ctx seen t) fields
  | Hir.Ty_error_union (payload, _) -> vec_in_type ctx seen payload
  | Hir.Ty_fn fn_ty -> (
      match
        List.find_map (fun (_, t, _) -> vec_in_type ctx seen t) fn_ty.Hir.params
      with
      | Some _ as found -> found
      | None -> vec_in_type ctx seen fn_ty.Hir.ret)
  | Hir.Ty_named path -> (
      let name = match List.rev path with n :: _ -> n | [] -> "" in
      if List.mem name seen then None
      else
        match T.struct_fields ctx path with
        | Some fields ->
            List.find_map
              (fun (f : Hir.field) -> vec_in_type ctx (name :: seen) f.Hir.fty)
              fields
        | None -> (
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.find_map
                  (fun (v : Hir.variant) ->
                    List.find_map
                      (fun (f : Hir.field) ->
                        vec_in_type ctx (name :: seen) f.Hir.fty)
                      v.Hir.vpayload)
                  variants
            | None -> None))
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      None

let vec_c_boundary_message vec_ty =
  Hir_pp.ty_to_string vec_ty
  ^ " cannot cross the C boundary. Pass a pointer to the lanes or an array \
     instead"

let validate_extern ctx span (_item : Ast.item) linkage_opt param_tys ret_ty =
  (match linkage_opt with
  | Some linkage ->
      let arch = ctx.target.Va_base.Target.arch in
      let os = ctx.target.Va_base.Target.os in
      let ok =
        match
          String.lowercase_ascii
            (let t = String.trim linkage in
             if String.length t >= 2 && t.[0] = '"' then
               String.sub t 1 (String.length t - 2)
             else t)
        with
        | "c" -> true
        | "sysv" | "sysv64" ->
            arch = Va_base.Target.X86_64 && os <> Va_base.Target.Windows
        | "win64" -> arch = Va_base.Target.X86_64
        | "stdcall" | "fastcall" | "cdecl" -> arch = Va_base.Target.X86
        | "aapcs" -> arch = Va_base.Target.Aarch64
        | _ -> false
      in
      if not ok then
        error ctx "E0300" span
          ("unsupported calling convention \"" ^ linkage ^ "\" on this target");
      List.iter
        (fun ty ->
          match vec_in_type ctx [] ty with
          | Some vec_ty ->
              error ctx "E0300" span (vec_c_boundary_message vec_ty)
          | None ->
              if not (c_representable ctx [] ty) then
                error ctx "E0300" span
                  ("type " ^ Hir_pp.ty_to_string ty
                 ^ " is not C-representable at an extern boundary"))
        (ret_ty :: param_tys)
  | None -> ());
  ()

let inline_of_attrs (attrs : Ast.attribute list) =
  List.fold_left
    (fun acc (attr : Ast.attribute) ->
      if attr.aname.name = "inline" then
        match attr_name_arg attr with
        | Some mode -> Some mode
        | None -> Some "hint"
      else acc)
    None attrs

let cold_of_attrs (attrs : Ast.attribute list) =
  List.exists (fun (attr : Ast.attribute) -> attr.aname.name = "cold") attrs

let deprecated_of_attrs (attrs : Ast.attribute list) =
  List.fold_left
    (fun acc (attr : Ast.attribute) ->
      if attr.aname.name = "deprecated" then attr_string_arg attr else acc)
    None attrs

(* #[narrows(param, Type)] on a bool-returning function: when the call
   is true, the argument passed for [param] has type [Type]. The
   compiler trusts the declaration, like TypeScript type predicates;
   the body is still checked as ordinary code. *)
let guard_of_attrs ctx (sig_ : Ast.fn_sig) (attrs : Ast.attribute list) =
  List.find_map
    (fun (attr : Ast.attribute) ->
      if attr.aname.name <> "narrows" then None
      else
        match attr.aargs with
        | [ { Ast.edesc = Ast.Expr_name [ param ]; _ }; ty_expr ] -> (
            let ty =
              match ty_expr.Ast.edesc with
              | Ast.Expr_type ty -> Some (T.resolve_ty ctx ty)
              | Ast.Expr_name path ->
                  Some
                    (T.resolve_ty ctx
                       {
                         Ast.tdesc = Ast.Ty_name path;
                         tspan = ty_expr.Ast.espan;
                       })
              | _ -> None
            in
            let index =
              let rec go i = function
                | [] -> None
                | (p : Ast.param) :: rest -> (
                    match p.Ast.pdesc with
                    | Ast.Param_name id when id.name = param.name -> Some i
                    | _ -> go (i + 1) rest)
              in
              go 0 sig_.Ast.params
            in
            match (index, ty) with
            | Some i, Some ty -> Some (i, ty)
            | _ ->
                error ctx "E0300" attr.aspan
                  ("#[narrows(" ^ param.name
                 ^ ", ...)] does not name a parameter of this function");
                None)
        | _ -> None)
    attrs
