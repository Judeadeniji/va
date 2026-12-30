open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let visibility = function
  | Ast.Private -> Hir.Private
  | Ast.Pub -> Hir.Pub
  | Ast.Pub_package -> Hir.Pub_package

(* Keep an explicit discriminant visible to later classification
   (@is_zero_valid): literal and negated-literal forms carry their
   value, anything else is marked invalid so callers stay
   conservative instead of assuming auto-increment from 0. The item
   checker still typechecks the real expression. *)
let discriminant_expr (e : Ast.expr) : Hir.expr =
  let mk edesc = { Hir.ety = Hir.Ty_int Hir.I64; edesc; espan = e.espan } in
  match e.edesc with
  | Ast.Expr_literal lit ->
      let kind =
        match lit.lkind with
        | Ast.Lit_int -> Hir.Lit_int
        | Ast.Lit_float -> Hir.Lit_float
        | Ast.Lit_string -> Hir.Lit_string
        | Ast.Lit_raw_string -> Hir.Lit_raw_string
        | Ast.Lit_fenced_string -> Hir.Lit_fenced_string
        | Ast.Lit_char -> Hir.Lit_char
        | Ast.Lit_bool -> Hir.Lit_bool
      in
      mk (Hir.Expr_literal (kind, lit.ltext))
  | Ast.Expr_unary (Ast.Neg, inner) -> (
      match inner.edesc with
      | Ast.Expr_literal lit ->
          mk (Hir.Expr_literal (Hir.Lit_int, "-" ^ lit.ltext))
      | _ -> mk Hir.Expr_invalid)
  | _ -> mk Hir.Expr_invalid

let collect_decls ctx (file : Ast.file) : decls =
  let structs = ref [] in
  let enums = ref [] in
  let aliases = ref [] in
  let seen = ref [] in
  let reserved =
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
      "f16";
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
  in
  (* Separate type/value namespaces (user ruling 2026-12-28): a struct and
     a function may share a name. *)
  let declare ns name span =
    if ns = `Type && List.mem name reserved then
      error ctx "E0201" span
        ("`" ^ name ^ "` is a builtin type name and cannot be redeclared")
    else if List.mem (ns, name) !seen then
      error ctx "E0201" span ("duplicate declaration of `" ^ name ^ "`")
    else seen := (ns, name) :: !seen
  in
  (* First pass: names only, so field types can reference later decls. *)
  List.iter
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_struct s ->
          declare `Type s.sname.name s.sname.nspan;
          structs := (s.sname.name, [], visibility s.svis) :: !structs
      | Ast.Item_enum e ->
          declare `Type e.ename.name e.ename.nspan;
          enums := (e.ename.name, e.eerror, [], visibility e.evis) :: !enums
      | Ast.Item_type_alias a ->
          declare `Type a.tname.name a.tname.nspan;
          aliases := (a.tname.name, a.tty) :: !aliases
      | Ast.Item_fn f ->
          (match (f.fowner, f.fvis) with
          | None, Ast.Pub_package
            when List.exists
                   (fun (param : Ast.param) ->
                     match param.pdesc with
                     | Ast.Param_name id -> id.name = "self"
                     | Ast.Param_pattern _ | Ast.Param_variadic -> false)
                   f.fsig.params ->
              warn ctx "W0003" f.fname.nspan
                ("legacy method definition `" ^ f.fname.name
               ^ "`: methods are now defined owner-qualified, for \
                  example                   `pub fn Owner.method(self: \
                  Owner)`. Run `va fix` for an                   unambiguous \
                  conversion, or convert it manually; it is \
                  no                   longer discovered from its name")
          | _ -> ());
          declare `Value (Ast.fn_symbol_name f.fowner f.fname) f.fname.nspan
      | Ast.Item_binding b -> (
          match b.bpattern.pat_desc with
          | Ast.Pat_name id -> declare `Value id.name id.nspan
          | _ -> ())
      | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid -> ())
    file.fitems;
  (* Declarations already in [ctx] stay visible unless this file
     redeclares the name, in which case the file's declaration shadows
     it. Checked-dead top-level branches rely on this: their types
     register like taken types and shadow taken names while checked,
     and field types may reference taken declarations. *)
  let shadowed name =
    List.exists (fun (n, _, _) -> n = name) !structs
    || List.exists (fun (n, _, _, _) -> n = name) !enums
    || List.mem_assoc name !aliases
  in
  let base_structs =
    List.filter (fun (n, _, _) -> not (shadowed n)) ctx.decls.structs
  in
  let base_enums =
    List.filter (fun (n, _, _, _) -> not (shadowed n)) ctx.decls.enums
  in
  let base_aliases =
    List.filter (fun (n, _) -> not (shadowed n)) ctx.decls.aliases
  in
  let ctx0 =
    {
      ctx with
      decls =
        {
          structs = !structs @ base_structs;
          enums = !enums @ base_enums;
          aliases = !aliases @ base_aliases;
        };
    }
  in
  (* Second pass: resolve fields/variants with all names in scope. *)
  let structs =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_struct s ->
            Some
              ( s.sname.name,
                List.map (T.resolve_field ctx0) s.sfields,
                visibility s.svis )
        | _ -> None)
      file.fitems
  in
  let enums =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_enum e ->
            let variants =
              List.map
                (fun (v : Ast.variant) ->
                  {
                    Hir.vname = v.vname.name;
                    vpayload = List.map (T.resolve_field ctx0) v.vpayload;
                    vdiscriminant = Option.map discriminant_expr v.vdiscriminant;
                    vspan = v.vspan;
                  })
                e.evariants
            in
            Some (e.ename.name, e.eerror, variants, visibility e.evis)
        | _ -> None)
      file.fitems
  in
  (* D-TYP-4: a struct/enum containing itself by value has infinite
     size; indirection (pointer, slice, str, fn) breaks the cycle. *)
  let decls =
    {
      structs = structs @ base_structs;
      enums = enums @ base_enums;
      aliases = !aliases @ base_aliases;
    }
  in
  let ctx1 = { ctx with decls } in
  let rec contains stack ty =
    match ty with
    | Hir.Ty_named path -> (
        let name = match List.rev path with n :: _ -> n | [] -> "" in
        if List.mem path stack then Some name
        else
          match T.struct_fields ctx1 path with
          | Some fields ->
              List.find_map
                (fun (f : Hir.field) -> contains (path :: stack) f.fty)
                fields
          | None -> (
              match T.enum_variants ctx1 path with
              | Some (_, variants) ->
                  List.find_map
                    (fun (v : Hir.variant) ->
                      List.find_map
                        (fun (f : Hir.field) -> contains (path :: stack) f.fty)
                        v.vpayload)
                    variants
              | None -> None))
    | Hir.Ty_optional inner | Hir.Ty_array (_, inner) | Hir.Ty_vec (inner, _) ->
        contains stack inner
    | Hir.Ty_tuple elems -> List.find_map (contains stack) elems
    | Hir.Ty_range t -> contains stack t
    | Hir.Ty_record fields ->
        List.find_map (fun (_, t, _) -> contains stack t) fields
    | Hir.Ty_union members -> List.find_map (contains stack) members
    | Hir.Ty_error_union (payload, _) -> contains stack payload
    | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
    | Hir.Ty_char | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
    | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _ | Hir.Ty_fn _ | Hir.Ty_error
    | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
    | Hir.Ty_type | Hir.Ty_invalid ->
        None
  in
  List.iter
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_struct s -> (
          match
            List.find_map
              (fun (f : Ast.field) ->
                contains [ [ s.sname.name ] ] (T.resolve_ty ctx1 f.fty))
              s.sfields
          with
          | Some cycle ->
              error ctx "E0320" s.sname.nspan
                ("struct `" ^ s.sname.name
               ^ "` contains itself by value through `" ^ cycle
               ^ "` has infinite size; use a pointer or slice")
          | None -> ())
      | Ast.Item_enum e -> (
          match
            List.find_map
              (fun (v : Ast.variant) ->
                List.find_map
                  (fun (f : Ast.field) ->
                    contains [ [ e.ename.name ] ] (T.resolve_ty ctx1 f.fty))
                  v.vpayload)
              e.evariants
          with
          | Some cycle ->
              error ctx "E0320" e.ename.nspan
                ("enum `" ^ e.ename.name
               ^ "` contains itself by value through `" ^ cycle
               ^ "` has infinite size; use a pointer or slice")
          | None -> ())
      | Ast.Item_fn _ | Ast.Item_type_alias _ | Ast.Item_binding _
      | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid ->
          ())
    file.fitems;
  decls

let fn_symbol ctx (item : Ast.item) =
  match item.idesc with
  | Ast.Item_fn f ->
      let fn_ty = T.fn_ty_of_sig ctx f.fsig in
      let fn_ty =
        match f.fsig.ret with
        | Some _ -> fn_ty
        | None -> (
            match List.assoc_opt f.fname.name ctx.inferred_rets with
            | Some ret -> { fn_ty with Hir.ret }
            | None -> fn_ty)
      in
      Some
        {
          Name_res.sname = Ast.fn_symbol_name f.fowner f.fname;
          sty = Hir.Ty_fn fn_ty;
          smutable = false;
          skind =
            (if f.fextern <> None then Name_res.Extern_fn
             else if f.funsafe then Name_res.Unsafe_fn
             else Name_res.Module_fn);
          sdecl = Name_res.Decl_other;
          svis = visibility f.fvis;
          sspan = f.fname.nspan;
        }
  | _ -> None

let module_env checker ctx (file : Ast.file) =
  (* Symbol types are resolved again when items are checked; use a scratch
     diagnostic sink here so each error is reported once. *)
  let ctx = { ctx with diags = ref [] } in
  let symbols = ref [] in
  List.iter
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_fn _ -> (
          match fn_symbol ctx item with
          | Some sym -> symbols := sym :: !symbols
          | None -> ())
      | Ast.Item_binding b -> (
          match b.bpattern.pat_desc with
          | Ast.Pat_name id ->
              let ty =
                match
                  List.find_opt
                    (fun lr -> lr.lr_name = id.name)
                    ctx.local_reexports
                with
                | Some lr -> lr.lr_member.Hir.mem_ty
                | None -> (
                    match b.bty with
                    | Some t when not (T.has_invalid (T.resolve_ty ctx t)) ->
                        T.resolve_ty ctx t
                    | _ -> (
                        match b.binit with
                        | Some init -> (
                            match init.edesc with
                            | Ast.Expr_intrinsic
                                ( { Ast.name = "import"; _ },
                                  [ { Ast.edesc = Ast.Expr_literal lit; _ } ] )
                              -> (
                                match
                                  Typeck_fmt.decode_string_literal lit.ltext
                                with
                                | Some path -> Hir.Ty_module path
                                | None -> Hir.Ty_invalid)
                            | _ ->
                                let scratch =
                                  { ctx with diags = ref []; unsafe_depth = 1 }
                                in
                                (checker.expr scratch
                                   (Name_res.with_module (List.rev !symbols))
                                   ~expected:
                                     (Option.map (T.resolve_ty ctx) b.bty)
                                   init)
                                  .ety)
                        | None -> Hir.Ty_invalid))
              in
              symbols :=
                {
                  Name_res.sname = id.name;
                  sty = ty;
                  smutable = b.bkind = Ast.Bind_var;
                  skind =
                    (if
                       ty = Hir.Ty_module "builtin"
                       || match ty with Hir.Ty_module _ -> true | _ -> false
                     then Name_res.Import
                     else Name_res.Module_binding);
                  sdecl =
                    (match b.bkind with
                    | Ast.Bind_const -> Name_res.Decl_const
                    | Ast.Bind_comptime_const -> Name_res.Decl_comptime_const
                    | Ast.Bind_var -> Name_res.Decl_var);
                  svis = visibility b.bvis;
                  sspan = id.nspan;
                }
                :: !symbols
          | _ -> ())
      | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
      | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid ->
          ())
    file.fitems;
  Name_res.with_module (List.rev !symbols)

(* D-SYS-1 / D-FUN-8: extern boundary validation. *)
