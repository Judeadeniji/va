open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let visibility = function
  | Ast.Private -> Hir.Private
  | Ast.Pub -> Hir.Pub
  | Ast.Pub_package -> Hir.Pub_package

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
      | Ast.Item_fn f -> declare `Value f.fname.name f.fname.nspan
      | Ast.Item_binding b -> (
          match b.bpattern.pat_desc with
          | Ast.Pat_name id -> declare `Value id.name id.nspan
          | _ -> ())
      | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid -> ())
    file.fitems;
  let ctx0 =
    {
      ctx with
      decls = { structs = !structs; enums = !enums; aliases = !aliases };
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
                    vdiscriminant = None;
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
  let decls = { structs; enums; aliases = !aliases } in
  let ctx1 = { ctx with decls } in
  let rec contains stack ty =
    match ty with
    | Hir.Ty_named path -> (
        let name = match List.rev path with n :: _ -> n | [] -> "" in
        if List.mem name stack then Some name
        else
          match T.struct_fields ctx1 path with
          | Some fields ->
              List.find_map
                (fun (f : Hir.field) -> contains (name :: stack) f.fty)
                fields
          | None -> (
              match T.enum_variants ctx1 path with
              | Some (_, variants) ->
                  List.find_map
                    (fun (v : Hir.variant) ->
                      List.find_map
                        (fun (f : Hir.field) -> contains (name :: stack) f.fty)
                        v.vpayload)
                    variants
              | None -> None))
    | Hir.Ty_optional inner | Hir.Ty_array (_, inner) -> contains stack inner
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
                contains [ s.sname.name ] (T.resolve_ty ctx1 f.fty))
              s.sfields
          with
          | Some cycle ->
              error ctx "E0320" s.sname.nspan
                ("struct `" ^ s.sname.name
               ^ "` contains itself by value through `" ^ cycle
               ^ "` has infinite size (D-TYP-4); use a pointer or slice")
          | None -> ())
      | Ast.Item_enum e -> (
          match
            List.find_map
              (fun (v : Ast.variant) ->
                List.find_map
                  (fun (f : Ast.field) ->
                    contains [ e.ename.name ] (T.resolve_ty ctx1 f.fty))
                  v.vpayload)
              e.evariants
          with
          | Some cycle ->
              error ctx "E0320" e.ename.nspan
                ("enum `" ^ e.ename.name
               ^ "` contains itself by value through `" ^ cycle
               ^ "` has infinite size (D-TYP-4); use a pointer or slice")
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
          Name_res.sname = f.fname.name;
          sty = Hir.Ty_fn fn_ty;
          smutable = false;
          skind =
            (if f.fextern <> None then Name_res.Extern_fn
             else Name_res.Module_fn);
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
                match b.bty with
                | Some t -> T.resolve_ty ctx t
                | None -> (
                    match b.binit with
                    | Some init -> (
                        match init.edesc with
                        | Ast.Expr_intrinsic
                            ( { Ast.name = "import"; _ },
                              [ { Ast.edesc = Ast.Expr_literal lit; _ } ] ) -> (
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
                               ~expected:None init)
                              .ety)
                    | None -> Hir.Ty_invalid)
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
  | Hir.Ty_str | Hir.Ty_slice _
  | Hir.Ty_array (None, _)
  | Hir.Ty_range _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_join_handle _ | Hir.Ty_optional _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

(* Attribute validation (Q-SYN-4): every #[...] must be known for its
   position and well-formed; unknown or misplaced attributes are errors,
   never silently ignored. Known-but-unimplemented attributes also error
   until their semantics land, except documented optimization hints. *)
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
      | "struct", ("packed" | "c") ->
          if attr.aargs <> [] then
            bad_args ("#[" ^ name ^ "] takes no arguments")
      | "struct", "align" -> (
          match attr_int_arg attr with
          | Some n when n > 0 && n land (n - 1) = 0 && n <= 4096 -> ()
          | _ ->
              bad_args
                "#[align(N)] requires a power-of-two N in 1..4096 (D-TYP-4)")
      | "field", "align" -> unimplemented ()
      | "enum", "repr" -> unimplemented ()
      | "fn", "inline" -> (
          match attr.aargs with
          | [] -> ()
          | _ -> (
              match attr_name_arg attr with
              | Some ("always" | "never") -> ()
              | _ -> bad_args "#[inline] takes always or never (D-FUN-7)"))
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
                  ("unsupported #[callconv(\"" ^ conv
                 ^ "\")] on this target (D-FUN-8)")
          | None -> bad_args "#[callconv] takes one string argument (D-FUN-8)")
      | "fn", "link" -> (
          match attr_string_arg attr with
          | Some lib when lib <> "" -> ()
          | _ ->
              bad_args "#[link] takes one non-empty string argument (D-SYS-1)")
      | "fn", ("blocking" | "naked" | "interrupt" | "no_rt") -> unimplemented ()
      | "fn", "max_stack" -> unimplemented ()
      | _, "deprecated" -> (
          match attr_string_arg attr with
          | Some _ -> ()
          | None -> bad_args "#[deprecated] takes one string argument")
      | _, "allow" -> (
          match attr_name_arg attr with
          | Some _ -> ()
          | None -> bad_args "#[allow] takes one warning name (D-DIA-6)")
      | "binding", "thread_local" -> unimplemented ()
      | "test", "tag" -> (
          match attr_string_arg attr with
          | Some _ -> ()
          | None -> bad_args "#[tag] takes one string argument")
      | ( _,
          ( "packed" | "c" | "align" | "inline" | "cold" | "callconv" | "link"
          | "blocking" | "naked" | "interrupt" | "no_rt" | "max_stack"
          | "thread_local" | "tag" | "repr" | "shared" | "cfg" | "name" ) ) ->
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
          ("unsupported calling convention \"" ^ linkage
         ^ "\" on this target (D-SYS-1, D-FUN-8)");
      List.iter
        (fun ty ->
          if not (c_representable ctx [] ty) then
            error ctx "E0300" span
              ("type " ^ Hir_pp.ty_to_string ty
             ^ " is not C-representable at an extern boundary (D-SYS-1)"))
        (ret_ty :: param_tys)
  | None -> ());
  ()

let check_item checker ctx env (item : Ast.item) : Hir.item =
  let span = item.ispan in
  let mk idesc = { Hir.idesc; ispan = span } in
  (match item.idesc with
  | Ast.Item_fn _ -> validate_attributes ctx ~position:"fn" item.iattrs
  | Ast.Item_struct s ->
      validate_attributes ctx ~position:"struct" item.iattrs;
      let layout = layout_of_attrs item.iattrs in
      if layout.Hir.lpacked && layout.Hir.lc then
        error ctx "E0300" span "#[packed] and #[c] layouts conflict (D-TYP-4)";
      List.iter
        (fun (f : Ast.field) ->
          validate_attributes ctx ~position:"field" f.fattrs)
        s.sfields
  | Ast.Item_enum e ->
      validate_attributes ctx ~position:"enum" item.iattrs;
      List.iter
        (fun (v : Ast.variant) ->
          validate_attributes ctx ~position:"variant" v.vattrs;
          List.iter
            (fun (f : Ast.field) ->
              validate_attributes ctx ~position:"field" f.fattrs)
            v.vpayload)
        e.evariants
  | Ast.Item_type_alias _ ->
      validate_attributes ctx ~position:"type alias" item.iattrs
  | Ast.Item_binding _ ->
      validate_attributes ctx ~position:"binding" item.iattrs
  | Ast.Item_test _ -> validate_attributes ctx ~position:"test" item.iattrs
  | Ast.Item_comptime _ | Ast.Item_invalid ->
      validate_attributes ctx ~position:"item" item.iattrs);
  match item.idesc with
  | Ast.Item_fn f ->
      let hparams =
        List.filter_map
          (fun (p : Ast.param) ->
            match p.pdesc with
            | Ast.Param_variadic -> None
            | Ast.Param_name _ | Ast.Param_pattern _ ->
                Some (T.resolve_param ctx p))
          f.fsig.params
      in
      let variadic =
        List.exists
          (fun (p : Ast.param) -> p.pdesc = Ast.Param_variadic)
          f.fsig.params
      in
      if variadic && f.fextern = None then
        error ctx "E0302" span
          "bare `...` variadic is only allowed on extern declarations (D-FUN-5)";
      let rest_count =
        List.length (List.filter (fun p -> p.Hir.prest) hparams)
      in
      if rest_count > 1 then
        error ctx "E0302" span "at most one rest parameter (D-FUN-5)";
      let annotated_ret = Option.map (T.resolve_ty ctx) f.fsig.ret in
      let hparams_ref = ref [] in
      let body_env =
        List.fold_left2
          (fun env (p : Ast.param) (hp : Hir.param) ->
            match p.pdesc with
            | Ast.Param_name id ->
                check_import_shadow ctx id.name id.nspan;
                hparams_ref := hp :: !hparams_ref;
                fst
                  (Name_res.define env
                     {
                       Name_res.sname = id.name;
                       sty = hp.Hir.pty;
                       smutable = false;
                       skind = Name_res.Param;
                       svis = Hir.Private;
                       sspan = id.nspan;
                     })
            | Ast.Param_pattern pat ->
                let env', hpat = checker.pattern ctx env hp.Hir.pty false pat in
                hparams_ref :=
                  { hp with Hir.ppattern = Some hpat } :: !hparams_ref;
                env'
            | Ast.Param_variadic -> env)
          (Name_res.push_scope env)
          (List.filter
             (fun (p : Ast.param) -> p.pdesc <> Ast.Param_variadic)
             f.fsig.params)
          hparams
      in
      let hbody, ret =
        match f.fbody with
        | None ->
            if f.fextern = None then
              error ctx "E0300" span "function without a body must be extern";
            (None, Option.value annotated_ret ~default:Hir.Ty_void)
        | Some body ->
            let ctx' =
              {
                ctx with
                ret_ty = annotated_ret;
                loops = [];
                narrowing = [];
                in_fn_body = true;
                current_comptime_params =
                  List.filter_map
                    (fun (p : Ast.param) ->
                      match (p.pcomptime, p.pdesc) with
                      | true, Ast.Param_name id -> Some id.name
                      | _ -> None)
                    f.fsig.params;
              }
            in
            let hb = checker.block ctx' body_env ~expected:annotated_ret body in
            let ret =
              match annotated_ret with
              | Some t ->
                  Typeck_expr.check_assignable ctx body.bspan hb.Hir.bty t
                    "function body";
                  t
              | None -> hb.Hir.bty
            in
            (Some hb, ret)
      in
      validate_extern ctx span item f.fextern
        (List.map (fun (p : Hir.param) -> p.Hir.pty) hparams)
        ret;
      (* D-RUN-1: exactly three main signatures. *)
      (if f.fname.name = "main" then
         let ret_ok =
           match ret with
           | Hir.Ty_void | Hir.Ty_int Hir.I32 -> true
           | Hir.Ty_error_union (Hir.Ty_void, _) -> true
           | _ -> false
         in
         if hparams <> [] || variadic || not ret_ok then
           error ctx "E0300" span
             "invalid main signature (D-RUN-1): void, void | error, or i32");
      mk
        (Hir.Item_fn
           {
             fname = f.fname.name;
             fvis = visibility f.fvis;
             fparams = List.rev !hparams_ref;
             fret = ret;
             fvariadic = variadic;
             fextern = f.fextern;
             flink_libs = link_libs_of_attrs item.iattrs;
             fbody = hbody;
           })
  | Ast.Item_struct s ->
      let seen = ref [] in
      List.iter
        (fun (f : Ast.field) ->
          if List.mem f.fname.name !seen then
            error ctx "E0201" f.fname.nspan
              ("duplicate field `" ^ f.fname.name ^ "` in struct `"
             ^ s.sname.name ^ "`")
          else seen := f.fname.name :: !seen)
        s.sfields;
      let fields =
        match T.struct_fields ctx [ s.sname.name ] with
        | Some fs -> fs
        | None -> List.map (T.resolve_field ctx) s.sfields
      in
      mk
        (Hir.Item_struct
           {
             sname = s.sname.name;
             svis = visibility s.svis;
             sfields = fields;
             slayout = layout_of_attrs item.iattrs;
           })
  | Ast.Item_enum e ->
      let seen = ref [] in
      List.iter
        (fun (v : Ast.variant) ->
          if List.mem v.vname.name !seen then
            error ctx "E0201" v.vname.nspan
              ("duplicate variant `" ^ v.vname.name ^ "` in enum `"
             ^ e.ename.name ^ "`")
          else seen := v.vname.name :: !seen)
        e.evariants;
      let variants =
        match T.enum_variants ctx [ e.ename.name ] with
        | Some (_, vs) ->
            List.map2
              (fun (v : Ast.variant) (hv : Hir.variant) ->
                let disc =
                  Option.map
                    (checker.expr ctx env ~expected:(Some (Hir.Ty_int Hir.I64)))
                    v.vdiscriminant
                in
                { hv with Hir.vdiscriminant = disc })
              e.evariants vs
        | None -> []
      in
      if e.eerror then
        List.iter
          (fun (v : Hir.variant) ->
            if v.Hir.vpayload <> [] then
              error ctx "E0300" v.Hir.vspan
                "error enum variants carry no payload (D-ERR-8)")
          variants;
      mk
        (Hir.Item_enum
           {
             ename = e.ename.name;
             evis = visibility e.evis;
             ebacking = Option.map (T.resolve_ty ctx) e.ebacking;
             eerror = e.eerror;
             evariants = variants;
           })
  | Ast.Item_type_alias a ->
      mk
        (Hir.Item_type_alias
           {
             tname = a.tname.name;
             tvis = visibility a.tvis;
             tty = T.resolve_ty ctx a.tty;
           })
  | Ast.Item_binding b ->
      let _, hitem = Typeck_stmt.check_binding checker ctx env b span in
      hitem
  | Ast.Item_test t ->
      if not ctx.include_tests then mk Hir.Item_pruned
      else
        let hb =
          checker.block
            {
              ctx with
              ret_ty = Some Hir.Ty_void;
              loops = [];
              in_fn_body = true;
            }
            env ~expected:None t.test_body
        in
        mk
          (Hir.Item_test
             {
               test_name = t.test_name.ltext;
               test_bench = t.test_bench;
               test_body = hb;
             })
  | Ast.Item_comptime _ ->
      (* Non-builtin comptime-if at item level: kept as pruned marker;
         general comptime evaluation is not Phase 2 (D-MET-1). *)
      mk Hir.Item_pruned
  | Ast.Item_invalid -> mk Hir.Item_invalid

let lower_file checker ~target ~name ?(user_modules = [])
    ?(imported_structs = []) (file : Ast.file) =
  let aliases = Builtin_prune.builtin_aliases file in
  let pruned = Builtin_prune.prune_file target file in
  let ctx0 =
    make_ctx ~target ~builtin_aliases:aliases ~user_modules
      { structs = []; enums = []; aliases = [] }
  in
  (* D-MET-1: collect comptime fns and evaluate comptime consts in order. *)
  let comptime_fns =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_fn { fname; fsig; fbody = Some body; _ } ->
            Some (fname.name, fsig, body)
        | _ -> None)
      pruned.fitems
  in
  let comptime_consts =
    List.fold_left
      (fun acc (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bkind = Ast.Bind_comptime_const;
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit = Some init;
              _;
            } -> (
            match Typeck_comptime.eval ~consts:acc ~fns:comptime_fns init with
            | Some v -> (id.name, v) :: acc
            | None ->
                error ctx0 "E0318" item.ispan
                  "comptime const initializer is not compile-time evaluable \
                   (D-MET-1)";
                acc)
        | _ -> acc)
      [] pruned.fitems
  in
  (* Item-level comptime-if over user constants (comptime const or plain
     const with evaluable initializer), splicing the taken branch's
     declarations before decl collection. *)
  let if_consts =
    List.fold_left
      (fun acc (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bkind = Ast.Bind_const;
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit = Some init;
              _;
            } -> (
            match
              Typeck_comptime.eval ~consts:(acc @ comptime_consts)
                ~fns:comptime_fns init
            with
            | Some v -> (id.name, v) :: acc
            | None -> acc)
        | _ -> acc)
      [] pruned.fitems
    @ comptime_consts
  in
  let pruned =
    let rec splice_item (item : Ast.item) : Ast.item list =
      match item.idesc with
      | Ast.Item_comptime { Ast.edesc = Ast.Expr_if ife; _ } -> (
          match
            Typeck_comptime.eval ~consts:if_consts ~fns:comptime_fns ife.if_cond
          with
          | Some (Typeck_comptime.VBool true) -> decls_of_block ife.if_then
          | Some (Typeck_comptime.VBool false) -> (
              match ife.if_else with
              | None -> []
              | Some (Ast.Else_block b) -> decls_of_block b
              | Some (Ast.Else_if x) ->
                  splice_item { item with Ast.idesc = Ast.Item_comptime x })
          | _ ->
              error ctx0 "E0318" item.ispan
                "item-level comptime-if condition is not compile-time \
                 evaluable (D-MET-4)";
              [])
      | _ -> [ item ]
    and decls_of_block (b : Ast.block) =
      List.concat_map
        (fun (s : Ast.stmt) ->
          match s.sdesc with Ast.Stmt_decl item -> splice_item item | _ -> [])
        b.bstmts
    in
    { pruned with Ast.fitems = List.concat_map splice_item pruned.fitems }
  in
  let decls = collect_decls ctx0 pruned in
  let comptime_params =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_fn { fname; fsig; _ } ->
            let names =
              List.filter_map
                (fun (param : Ast.param) ->
                  match (param.pcomptime, param.pdesc) with
                  | true, Ast.Param_name id -> Some id.name
                  | _ -> None)
                fsig.params
            in
            if names = [] then None else Some (fname.name, names)
        | _ -> None)
      pruned.fitems
  in
  let import_aliases =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              binit =
                Some
                  {
                    Ast.edesc =
                      Ast.Expr_intrinsic
                        ( { Ast.name = "import"; _ },
                          [ { Ast.edesc = Ast.Expr_literal lit; _ } ] );
                    _;
                  };
              _;
            } -> (
            match Typeck_fmt.decode_string_literal lit.ltext with
            | Some path -> Some (id.name, path)
            | None -> None)
        | _ -> None)
      pruned.fitems
  in
  let ctx =
    {
      ctx0 with
      decls;
      comptime_consts;
      comptime_fns;
      comptime_params;
      imported_structs;
      import_aliases;
    }
  in
  (* Uniform return inference for all functions, private or public
     (user ruling 2026-12-28): fixpoint over unannotated bodies so mutual
     recursion resolves; explicit annotation still checked in check_item. *)
  let ctx =
    let rec iterate ctx rounds =
      if rounds <= 0 then ctx
      else
        let env = module_env checker ctx pruned in
        let inferred =
          List.filter_map
            (fun (item : Ast.item) ->
              match item.idesc with
              | Ast.Item_fn
                  { fname; fsig = { ret = None; _ }; fbody = Some _; _ } -> (
                  let scratch = { ctx with diags = ref [] } in
                  let hitem = check_item checker scratch env item in
                  match hitem.Hir.idesc with
                  | Hir.Item_fn { fret; _ } -> Some (fname.name, fret)
                  | _ -> None)
              | _ -> None)
            pruned.fitems
        in
        if inferred = ctx.inferred_rets then ctx
        else iterate { ctx with inferred_rets = inferred } (rounds - 1)
    in
    iterate ctx 10
  in
  let env = module_env checker ctx pruned in
  (* Module binding types inferred from initializers need a second pass
     once items are checked; check items in order with module env. *)
  let items = List.map (check_item checker ctx env) pruned.fitems in
  if has_errors ctx then Error (diagnostics ctx)
  else Ok { Hir.mname = name; mitems = items }
