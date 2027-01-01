open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let is_direct_only_builtin module_name member =
  match (module_name, member) with
  | "thread", ("spawn" | "scope") -> true
  | "backdrop", ("root" | "with_cancel") -> true
  | "os", "errno" -> true
  | _ -> false

(* Canonical package identity for compiler-backed surface members:
   an implementation module ([thread/src/parallel.va]) spells the
   same surface as its package entry ([thread]). *)
let surface_module_name module_name =
  match String.split_on_char '/' module_name with
  | pkg :: _ :: _ when T.is_stdlib_module pkg -> pkg
  | _ -> module_name

let check_direct_only ctx module_name member span =
  let module_name = surface_module_name module_name in
  if is_direct_only_builtin module_name member && not ctx.direct_builtin_call
  then
    error ctx "E0300" span
      ("`" ^ module_name ^ "." ^ member
     ^ "` can only be called directly, for example `" ^ module_name ^ "."
     ^ member ^ "(...)`. It cannot be stored in a variable or passed around")

(* Allocator names are not flat mem members (no flat aliases):
   [mem.gpa()] and [mem.Gpa] name the [mem.heap] spelling. *)
let mem_heap_member_hint module_name member =
  if
    module_name = "mem"
    && List.mem member
         [
           "fixed";
           "page";
           "page_size";
           "page_thread_safe";
           "arena";
           "gpa";
           "debug";
           "debug_with_config";
           "Fixed";
           "Arena";
           "Gpa";
           "GpaStats";
           "DebugAllocator";
           "DebugConfig";
           "DebugViolation";
         ]
  then ". The allocators live under `mem.heap`: write `mem.heap." ^ member ^ "`"
  else ""

let legacy_method_of members id_name =
  List.find_map
    (fun (m : Hir.member) ->
      match String.split_on_char '$' m.mem_name with
      | [ owner; method_name ] ->
          let snake =
            let buf = Buffer.create 16 in
            String.iteri
              (fun i c ->
                if c >= 'A' && c <= 'Z' then (
                  if i > 0 then Buffer.add_char buf '_';
                  Buffer.add_char buf (Char.lowercase_ascii c))
                else Buffer.add_char buf c)
              owner;
            Buffer.contents buf
          in
          let short =
            if String.starts_with ~prefix:"from_" method_name then
              String.sub method_name 5 (String.length method_name - 5)
            else method_name
          in
          if
            snake ^ "_" ^ method_name = id_name || snake ^ "_" ^ short = id_name
          then Some method_name
          else None
      | _ -> None)
    members

let rec check_name ctx env path span =
  let names = path_names path in
  match names with
  | [ name ] -> (
      (match List.assoc_opt name ctx.deprecated with
      | Some msg when not (List.mem "deprecated" ctx.allowed_warnings) ->
          warn ctx "W0002" span
            ("`" ^ name ^ "` is deprecated: " ^ msg
           ^ ". It still works, but new code should not use it")
      | _ -> ());
      List.iter
        (fun (ptr, target, _, _) ->
          if ptr = name then invalidate_narrowing ctx env target)
        !(ctx.aliases);
      match narrowing_ty ctx env name with
      | Some ty -> mk ty (Hir.Expr_name names) span
      | None -> (
          match Name_res.lookup env name with
          | Some sym -> (
              if
                sym.Name_res.skind = Name_res.Module_binding
                && sym.smutable && ctx.unsafe_depth = 0
              then
                error ctx "E0400" span
                  ("accessing mutable module global `" ^ name
                 ^ "` requires an unsafe block");
              match
                if sym.Name_res.skind = Name_res.Module_binding then
                  List.find_opt
                    (fun lr -> lr.lr_name = name)
                    ctx.local_reexports
                else None
              with
              | Some lr -> (
                  match lr.lr_member.Hir.mem_kind with
                  | Hir.Member_template _ ->
                      error ctx "E0322" span
                        ("`" ^ name
                       ^ "` is a type function: it needs a type \
                          argument,                           for example `"
                       ^ name
                       ^ "(i32, ...)`. It cannot be used as a plain value");
                      mk Hir.Ty_invalid (Hir.Expr_name names) span
                  | _ ->
                      mk lr.lr_member.Hir.mem_ty
                        (Hir.Expr_name [ lr.lr_module; lr.lr_target ])
                        span)
              | None -> mk sym.sty (Hir.Expr_name names) span)
          | None ->
              if name = "void" then
                (* `void` is the unit type, and also its only value, so
                   `return void` works like a bare `return`. *)
                mk Hir.Ty_void Hir.Expr_null span
              else if List.mem name ctx.builtin_aliases then
                mk (Hir.Ty_module "builtin") (Hir.Expr_name names) span
              else if T.is_unimported_stdlib ctx name then (
                T.error_unimported_stdlib ctx span name;
                mk Hir.Ty_invalid (Hir.Expr_name names) span)
              else if name = "panic" then
                mk
                  (Hir.Ty_fn
                     {
                       Hir.params = [ (Some "msg", Hir.Ty_str, false) ];
                       ret = Hir.Ty_never;
                       variadic = false;
                       comptime_params = [];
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
                       comptime_params = [];
                     })
                  (Hir.Expr_name names) span
              else if
                (* A primitive type name in value position denotes the
                   type itself, for comparison: [T == i32]. A local
                   binding with the same name wins above, because type
                   and value namespaces are separate. *)
                List.mem name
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
                    "never";
                    "error";
                    "type";
                  ]
              then mk Hir.Ty_type (Hir.Expr_name names) span
              else if
                List.exists (fun (n, _, _) -> n = name) ctx.decls.structs
                || List.exists (fun (n, _, _, _) -> n = name) ctx.decls.enums
                || List.mem_assoc name ctx.decls.aliases
              then mk Hir.Ty_type (Hir.Expr_name names) span
              else (
                error ctx "E0200" span
                  ("`" ^ name ^ "` is not defined here" ^ suggestion env name);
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
          if String.length head > 0 && head.[0] = '\x00' then
            (* Internal defining-module reference from a template body:
               trusted, visibility was checked at the template. *)
            check_module_path ctx head (List.tl names) names span
          else if List.mem head ctx.builtin_aliases then
            check_module_path ctx "builtin" (List.tl names) names span
          else if List.mem_assoc head ctx.import_aliases then
            check_module_path ctx
              (List.assoc head ctx.import_aliases)
              (List.tl names) names span
          else if T.is_unimported_stdlib ctx head then (
            T.error_unimported_stdlib ctx span head;
            mk Hir.Ty_invalid (Hir.Expr_name names) span)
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
                                comptime_params = [];
                              }
                        in
                        mk ty (Hir.Expr_name names) span
                    | None ->
                        error ctx "E0203" span
                          ("`" ^ variant ^ "` is not a variant of " ^ type_name);
                        mk Hir.Ty_invalid (Hir.Expr_name names) span)
                | None ->
                    error ctx "E0200" span
                      ("`" ^ String.concat "." names
                     ^ "` is not defined here. Check the spelling, or declare \
                        it before this point");
                    mk Hir.Ty_invalid (Hir.Expr_name names) span)
            | _ ->
                error ctx "E0200" span
                  ("`" ^ String.concat "." names
                 ^ "` is not defined here. Check the spelling, or declare it \
                    before this point");
                mk Hir.Ty_invalid (Hir.Expr_name names) span))
  | [] -> invalid span

and check_module_path ctx module_name rest names span =
  let trusted = String.length module_name > 0 && module_name.[0] = '\x00' in
  let module_name =
    if trusted then String.sub module_name 1 (String.length module_name - 1)
    else module_name
  in
  (* [builtin] facts are compiler constants with one canonical
     spelling in HIR, whatever alias the source used, so MIR lowering
     materializes them without knowing the alias. *)
  let names = if module_name = "builtin" then "builtin" :: rest else names in
  match
    if module_name = "builtin" then Typeck_builtin.check_path ctx rest span
    else None
  with
  | Some expr -> expr
  | None -> (
      match rest with
      | [ member ] -> (
          (* The member is the last step of the path, so its span is
             the tail of the whole path span: blame the member name,
             not the module qualifier before it. *)
          let member_span =
            {
              span with
              Va_base.Span.start_off =
                max span.Va_base.Span.start_off
                  (span.Va_base.Span.end_off - String.length member);
            }
          in
          match List.assoc_opt module_name ctx.user_modules with
          | Some members -> (
              match
                List.find_opt
                  (fun (m : Hir.member) -> m.mem_name = member)
                  members
              with
              | Some { Hir.mem_vis; _ } when trusted || mem_vis = Hir.Pub ->
                  (* Module-field shape: MIR lowering loads the member global
                 (or references the function) from this form. *)
                  field_of ctx
                    (mk
                       (Hir.Ty_module
                          (if trusted then "\x00" ^ module_name
                           else
                             Option.value
                               (List.assoc_opt module_name ctx.module_ids)
                               ~default:module_name))
                       (Hir.Expr_name [ module_name ]) span)
                    { Ast.name = member; nspan = span }
                    span
              | Some _ ->
                  error ctx "E0202" member_span
                    ("`" ^ member ^ "` is not `pub` in module `" ^ module_name
                   ^ "`, so it cannot be used here. Mark it `pub` in that \
                      module if it should be shared");
                  mk Hir.Ty_invalid (Hir.Expr_name names) span
              | None -> (
                  (* Associated backing defined in an implementation
                     module of the package, reached through the entry
                     re-export of its owner type. *)
                  match
                    if trusted then
                      List.find_map
                        (fun (mid, ms) ->
                          if
                            String.starts_with ~prefix:(module_name ^ "/") mid
                            && List.exists
                                 (fun (m : Hir.member) -> m.mem_name = member)
                                 ms
                          then Some mid
                          else None)
                        ctx.user_modules
                    else None
                  with
                  | Some defining ->
                      field_of ctx
                        (mk
                           (Hir.Ty_module ("\x00" ^ defining))
                           (Hir.Expr_name [ defining ]) span)
                        { Ast.name = member; nspan = span }
                        span
                  | None -> (
                      (* Compiler-backed members of a stdlib package
                     (thread.spawn, backdrop.root, io.stdout) live in
                     the surface table alongside the real sources.
                     HIR names are canonical, whatever alias was
                     written, so MIR recognition by name still works. *)
                      match T.module_member_ty module_name member with
                      | Some ty ->
                          check_direct_only ctx module_name member span;
                          mk ty
                            (Hir.Expr_name
                               [ surface_module_name module_name; member ])
                            span
                      | None -> (
                          match
                            legacy_method_of
                              (members
                              @ List.concat_map
                                  (fun (mid, ms) ->
                                    (* Implementation modules of the
                                       package, and siblings of an
                                       implementation module reached
                                       through a namespace re-export
                                       ([mem.heap.arena_reset] is
                                       defined beside heap/index.va). *)
                                    let dir_prefix =
                                      match
                                        String.rindex_opt module_name '/'
                                      with
                                      | Some i ->
                                          String.sub module_name 0 (i + 1)
                                      | None -> module_name ^ "/"
                                    in
                                    if
                                      String.starts_with
                                        ~prefix:(module_name ^ "/") mid
                                      || String.starts_with ~prefix:dir_prefix
                                           mid
                                    then ms
                                    else [])
                                  ctx.user_modules)
                              member
                          with
                          | Some method_name ->
                              error ctx "E0202" member_span
                                ("`" ^ member
                               ^ "` is not a module member: it is a method; \
                                  call it on its receiver as `" ^ method_name
                               ^ "()`");
                              mk Hir.Ty_invalid (Hir.Expr_name names) span
                          | None ->
                              error ctx "E0202" member_span
                                ("module `" ^ module_name ^ "` has no member `"
                               ^ member ^ "`"
                                ^ mem_heap_member_hint module_name member);
                              mk Hir.Ty_invalid (Hir.Expr_name names) span))))
          | None -> (
              match T.module_member_ty module_name member with
              | Some ty ->
                  check_direct_only ctx module_name member span;
                  mk ty
                    (Hir.Expr_name [ surface_module_name module_name; member ])
                    span
              | None ->
                  error ctx "E0202" member_span
                    (if module_name = "builtin" then
                       "module `builtin` has no member `" ^ member
                       ^ "`. The builtin facts are: os, arch, abi, endian, \
                          ptr_bits, simd_bits, cpu_has_fma, cpu_has_fp_round, \
                          optimize, compiler_version, target_name"
                     else
                       "module `" ^ module_name ^ "` has no member `" ^ member
                       ^ "`"
                       ^ mem_heap_member_hint module_name member
                       ^ ". Check the spelling against what that module \
                          provides");
                  mk Hir.Ty_invalid (Hir.Expr_name names) span))
      | member :: (_ :: _ as more) when module_name <> "builtin" -> (
          (* Re-export chain [mid.lib2.N] and enum variant [lib.Color.Red]:
         resolve through the member kind, not by guessing from names. *)
          match List.assoc_opt module_name ctx.user_modules with
          | Some members -> (
              match
                List.find_opt
                  (fun (m : Hir.member) -> m.mem_name = member)
                  members
              with
              | Some
                  {
                    Hir.mem_kind =
                      Hir.Member_binding { breexport = Some canonical; _ };
                    mem_vis;
                    _;
                  } -> (
                  match mem_vis with
                  | Hir.Private ->
                      error ctx "E0202" span
                        ("`" ^ member
                       ^ "` is not `pub`, so it stays inside its defining \
                          module. Mark it `pub` there if other modules need it"
                        );
                      mk Hir.Ty_invalid (Hir.Expr_name names) span
                  | Hir.Pub -> check_module_path ctx canonical more names span)
              | Some
                  {
                    Hir.mem_kind =
                      Hir.Member_reexport { target_module; target_name };
                    mem_vis;
                    _;
                  } -> (
                  match mem_vis with
                  | Hir.Private when not trusted ->
                      error ctx "E0202" span
                        ("`" ^ member
                       ^ "` is not `pub`, so it stays inside its defining \
                          module. Mark it `pub` there if other modules need it"
                        );
                      mk Hir.Ty_invalid (Hir.Expr_name names) span
                  | Hir.Private | Hir.Pub ->
                      check_module_path ctx target_module (target_name :: more)
                        names span)
              | Some
                  {
                    Hir.mem_kind = Hir.Member_enum (_, variants);
                    mem_vis = Hir.Private;
                    _;
                  } ->
                  error ctx "E0202" span
                    ("`" ^ member
                   ^ "` is not `pub`, so it cannot be used outside its package \
                      here. Mark it `pub` there if it should be shared");
                  mk Hir.Ty_invalid (Hir.Expr_name names) span
              | Some { Hir.mem_kind = Hir.Member_enum (_, variants); _ } -> (
                  match more with
                  | [ variant ] -> (
                      match
                        List.find_opt
                          (fun (v : Hir.variant) -> v.vname = variant)
                          variants
                      with
                      | Some v ->
                          let canonical =
                            match List.assoc_opt module_name ctx.module_ids with
                            | Some c -> c
                            | None -> module_name
                          in
                          let named = Hir.Ty_named [ canonical; member ] in
                          let ty =
                            if v.Hir.vpayload = [] then named
                            else
                              Hir.Ty_fn
                                {
                                  Hir.params =
                                    List.map
                                      (fun (f : Hir.field) ->
                                        (Some f.Hir.fname, f.Hir.fty, false))
                                      v.Hir.vpayload;
                                  ret = named;
                                  variadic = false;
                                  comptime_params = [];
                                }
                          in
                          mk ty
                            (Hir.Expr_name [ canonical; member; variant ])
                            span
                      | None ->
                          error ctx "E0203" span
                            ("`" ^ variant ^ "` is not a variant of " ^ member);
                          mk Hir.Ty_invalid (Hir.Expr_name names) span)
                  | _ ->
                      error ctx "E0202" span
                        ("unknown module path `" ^ String.concat "." names ^ "`");
                      mk Hir.Ty_invalid (Hir.Expr_name names) span)
              | Some
                  {
                    Hir.mem_ty = ty;
                    mem_vis = Hir.Pub | Hir.Private;
                    mem_kind =
                      Hir.Member_binding { breexport = None; _ } | Hir.Member_fn;
                    _;
                  } ->
                  (* Field of a module-level value: [lib.REC.x]. Keep the
                 module-field shape so comptime folding sees the member. *)
                  let _ = ty in
                  let base =
                    field_of ctx
                      (mk (Hir.Ty_module module_name)
                         (Hir.Expr_name [ module_name ]) span)
                      { Ast.name = member; nspan = span }
                      span
                  in
                  List.fold_left
                    (fun acc field ->
                      field_of ctx acc { Ast.name = field; nspan = span } span)
                    base more
              | _ ->
                  error ctx "E0202" span
                    ("unknown module path `" ^ String.concat "." names
                   ^ "`. Check each step: a module member, then a member of a \
                      re-exported module, an enum variant, or a field of a \
                      module-level value");
                  mk Hir.Ty_invalid (Hir.Expr_name names) span)
          | None ->
              error ctx "E0202" span
                ("unknown module path `" ^ String.concat "." names ^ "`");
              mk Hir.Ty_invalid (Hir.Expr_name names) span)
      | _ ->
          error ctx "E0202" span
            ("unknown module path `" ^ String.concat "." names ^ "`");
          mk Hir.Ty_invalid (Hir.Expr_name names) span)

(* When a field access names a method instead, say which kind of
   definition it is and how to call it, rather than reporting a
   missing field. *)
and method_field_message ctx (recv_ty : Hir.ty) (id : Ast.ident) : string option
    =
  let base =
    let rec go = function
      | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> go inner
      | Hir.Ty_named path -> (
          match List.rev path with
          | last :: _ -> (
              match String.split_on_char '$' last with
              | base :: _ -> Some base
              | [] -> None)
          | [] -> None)
      | _ -> None
    in
    go recv_ty
  in
  match base with
  | None -> None
  | Some base -> (
      let display = T.display_ty ctx recv_ty in
      let symbol_matches name =
        match String.split_on_char '$' name with
        | owner :: _ :: _ as parts -> (
            owner = base
            &&
            match List.rev parts with
            | last :: _ -> last = id.name
            | [] -> false)
        | _ -> false
      in
      let local =
        List.find_opt
          (fun (name, _, _) -> symbol_matches name)
          ctx.local_methods
      in
      let imported =
        List.find_map
          (fun (module_id, members) ->
            List.find_map
              (fun (m : Hir.member) ->
                if not (symbol_matches m.mem_name) then None
                else
                  let has_self =
                    match m.mem_ty with
                    | Hir.Ty_fn fn_ty -> (
                        match fn_ty.Hir.params with
                        | (Some "self", _, _) :: _ -> true
                        | _ -> false)
                    | _ -> (
                        match m.mem_kind with
                        | Hir.Member_template (item, _) -> (
                            match item.Va_syntax.Ast.idesc with
                            | Va_syntax.Ast.Item_fn f ->
                                List.exists
                                  (fun (param : Va_syntax.Ast.param) ->
                                    match param.Va_syntax.Ast.pdesc with
                                    | Va_syntax.Ast.Param_name pid ->
                                        pid.name = "self"
                                    | _ -> false)
                                  f.fsig.params
                            | _ -> false)
                        | _ -> false)
                  in
                  Some (module_id, has_self, m.mem_vis))
              members)
          ctx.user_modules
      in
      let assoc_message =
        "`" ^ id.name ^ "` is an associated definition on `" ^ display
        ^ "`; call it on the type, for example `" ^ display ^ "." ^ id.name
        ^ "(...)`, not on a value"
      in
      let value_message =
        "methods cannot be used as values; wrap it: `fn(value: " ^ display
        ^ ") { return value." ^ id.name ^ "() }`"
      in
      match (local, imported) with
      | Some (_, true, _), _ ->
          if ctx.direct_builtin_call then None else Some value_message
      | Some (_, false, _), _ -> Some assoc_message
      | None, Some (_, true, Hir.Pub) ->
          if ctx.direct_builtin_call then None else Some value_message
      | None, Some (module_id, true, _) ->
          if T.is_same_package ctx module_id then
            if ctx.direct_builtin_call then None else Some value_message
          else
            Some
              ("`" ^ id.name ^ "` is not `pub` on `" ^ display
             ^ "`, so it can only be called inside its own package")
      | None, Some (_, false, Hir.Pub) -> Some assoc_message
      | None, Some (module_id, false, _) ->
          if T.is_same_package ctx module_id then Some assoc_message
          else
            Some
              ("`" ^ id.name ^ "` is not `pub` on `" ^ display
             ^ "`, so it can only be called inside its own package")
      | None, None -> None)

and field_of ctx (recv : Hir.expr) (id : Ast.ident) span =
  Typeck_mem_gate.check_allocator_field ctx recv.ety id.name span;
  let reexport_redirect =
    match recv.ety with
    | Hir.Ty_module module_name -> (
        let trusted =
          String.length module_name > 0 && module_name.[0] = '\x00'
        in
        let module_name =
          if trusted then
            String.sub module_name 1 (String.length module_name - 1)
          else module_name
        in
        match List.assoc_opt module_name ctx.user_modules with
        | Some members -> (
            match
              List.find_opt
                (fun (m : Hir.member) -> m.mem_name = id.name)
                members
            with
            | Some
                {
                  Hir.mem_kind =
                    Hir.Member_reexport { target_module; target_name };
                  mem_vis;
                  _;
                }
              when trusted || mem_vis = Hir.Pub ->
                Some (target_module, target_name)
            | _ -> None)
        | None -> None)
    | _ -> None
  in
  match reexport_redirect with
  | Some (target_module, target_name) ->
      field_of ctx
        (mk (Hir.Ty_module target_module) (Hir.Expr_name [ target_module ]) span)
        { Ast.name = target_name; nspan = span }
        span
  | None -> (
      let ty =
        match recv.ety with
        | Hir.Ty_module module_name -> (
            let trusted =
              String.length module_name > 0 && module_name.[0] = '\x00'
            in
            let module_name =
              if trusted then
                String.sub module_name 1 (String.length module_name - 1)
              else module_name
            in
            match List.assoc_opt module_name ctx.user_modules with
            | Some members -> (
                match
                  List.find_opt
                    (fun (m : Hir.member) -> m.mem_name = id.name)
                    members
                with
                | Some { Hir.mem_kind = Hir.Member_template _; mem_vis; _ }
                  when (not trusted) && mem_vis = Hir.Private ->
                    error ctx "E0202" span
                      ("`" ^ id.name ^ "` is not `pub` in module `"
                     ^ module_name
                     ^ "`, so it cannot be used here. Mark it `pub` in that \
                        module if it should be shared");
                    Hir.Ty_invalid
                | Some { Hir.mem_kind = Hir.Member_template _; _ } ->
                    error ctx "E0322" span
                      ("`" ^ id.name
                     ^ "` is a type function: it needs a type argument, for \
                        example `" ^ module_name ^ "." ^ id.name
                     ^ "(i32, ...)`. It cannot be used as a plain value");
                    Hir.Ty_invalid
                | Some { Hir.mem_ty = t; mem_vis = Hir.Pub; _ } -> t
                | Some { Hir.mem_ty = t; _ } when trusted -> t
                | Some { Hir.mem_ty = t; mem_vis = Hir.Private; mem_kind; _ } ->
                    (* A method-only definition is reached through its
                     receiver, not as a module member. *)
                    let method_hint =
                      match (mem_kind, t) with
                      | Hir.Member_fn, Hir.Ty_fn fn_ty -> (
                          match fn_ty.Hir.params with
                          | params
                            when List.exists
                                   (fun (pname, _, _) -> pname = Some "self")
                                   params
                                 && String.contains id.name '_' ->
                              let i = String.index id.name '_' in
                              let method_name =
                                String.sub id.name (i + 1)
                                  (String.length id.name - i - 1)
                              in
                              ". It is a method: call it on its receiver as `"
                              ^ method_name ^ "()`"
                          | _ -> "")
                      | _ -> ""
                    in
                    error ctx "E0202" span
                      ("`" ^ id.name
                     ^ "` is not `pub`, so it stays inside its defining module"
                     ^ method_hint
                     ^ ". Mark it `pub` there if other modules need it");
                    Hir.Ty_invalid
                | None -> (
                    (* Hosted/compiler-backed members of a stdlib package
                   (io.stdout, fmt.println) live in the surface table
                   alongside the real package sources. *)
                    match T.module_member_ty module_name id.name with
                    | Some t -> t
                    | None ->
                        if module_name = "builtin" && id.name = "mode" then
                          error ctx "E0202" span
                            "`builtin.mode` does not exist. Use \
                             `builtin.optimize` instead. The `--mode` command \
                             line flag keeps its name"
                        else
                          error ctx "E0202" span
                            ("module `" ^ module_name ^ "` has no member `"
                           ^ id.name ^ "`"
                            ^ mem_heap_member_hint module_name id.name);
                        Hir.Ty_invalid))
            | None -> (
                match T.module_member_ty module_name id.name with
                | Some t ->
                    check_direct_only ctx module_name id.name span;
                    t
                | None ->
                    if module_name = "builtin" && id.name = "mode" then
                      error ctx "E0202" span
                        "`builtin.mode` does not exist. Use `builtin.optimize` \
                         instead. The `--mode` command line flag keeps its \
                         name"
                    else
                      error ctx "E0202" span
                        ("module `" ^ module_name ^ "` has no member `"
                       ^ id.name ^ "`"
                        ^ mem_heap_member_hint module_name id.name);
                    Hir.Ty_invalid))
        | Hir.Ty_named path -> (
            (* Granular field visibility: imported struct fields are private
           unless pub (user ruling 2026-12-28). When an accessor method
           carries the field's name, name it instead of suggesting the
           field be widened. *)
            let accessor_hint sname =
              if (sname = "Duration" || sname = "Instant") && id.name = "ns"
              then ". Use the `nanos()` accessor instead"
              else if sname = "Allocator" then
                ". Build one with `mem.allocator_from_raw` inside `unsafe`, \
                 dispatch raw through `mem.allocator_raw_alloc` and its \
                 siblings inside `unsafe`, or use the `mem` helpers"
              else if
                List.exists
                  (fun (_module_id, members) ->
                    List.exists
                      (fun (m : Hir.member) ->
                        (m.mem_name = id.name
                        || String.ends_with ~suffix:("$" ^ id.name) m.mem_name)
                        &&
                        match (m.mem_kind, m.mem_ty) with
                        | _, Hir.Ty_fn fn_ty ->
                            List.exists
                              (fun (pname, _, _) -> pname = Some "self")
                              fn_ty.Hir.params
                        | ( Hir.Member_template
                              ( {
                                  Va_syntax.Ast.idesc =
                                    Va_syntax.Ast.Item_fn { fsig; _ };
                                  _;
                                },
                                _ ),
                            _ ) ->
                            List.exists
                              (fun (param : Va_syntax.Ast.param) ->
                                match param.Va_syntax.Ast.pdesc with
                                | Va_syntax.Ast.Param_name id ->
                                    id.name = "self"
                                | _ -> false)
                              fsig.Va_syntax.Ast.params
                        | _ -> false)
                      members)
                  ctx.user_modules
              then ". Use the `" ^ id.name ^ "()` accessor instead"
              else ". Mark the field `pub` if it should be shared"
            in
            (* An unmarked field already produced its
               error; returning the field type would stack arity and
               argument errors on a call of it, so the access is
               invalid from here on. *)
            let diags_before = List.length !(ctx.diags) in
            (match path with
            | [ module_id; sname ] -> (
                (* Qualified imported type: fields are private unless pub;
               unmarked fields only inside the defining package,
               including when reached through a value. *)
                match
                  match T.struct_fields ctx path with
                  | Some _ as f -> f
                  | None ->
                      List.find_map
                        (fun (n, fields, _) ->
                          if n = sname then Some fields else None)
                        ctx.decls.structs
                with
                | Some fields -> (
                    match
                      List.find_opt
                        (fun (f : Hir.field) -> f.fname = id.name)
                        fields
                    with
                    | Some { Hir.fvis = Hir.Private; _ }
                      when (not (T.is_instantiation_of ctx module_id))
                           && not (T.is_same_package ctx module_id) ->
                        let display =
                          match String.split_on_char '$' sname with
                          | base :: _ -> base
                          | [] -> sname
                        in
                        error ctx "E0202" span
                          ("field `" ^ id.name ^ "` of `" ^ display
                         ^ "` is not `pub`, so it can only be used inside its \
                            own package" ^ accessor_hint sname)
                    | _ -> ())
                | None -> ())
            | [ sname ] -> (
                let local_fields =
                  match T.imported_instantiation_hash sname with
                  | Some hash
                    when T.is_imported_instantiation ctx sname
                         && not (T.in_instantiation ctx hash) -> (
                      match
                        List.find_opt
                          (fun (n, _, _) -> n = sname)
                          ctx.decls.structs
                      with
                      | Some (_, fields, _) -> Some fields
                      | None -> None)
                  | _ -> None
                in
                match
                  match local_fields with
                  | Some found -> Some (found, None)
                  | None ->
                      List.find_map
                        (fun (key, fields) ->
                          if
                            key = sname
                            || (not (String.contains sname '$'))
                               && String.ends_with ~suffix:("\x00" ^ sname) key
                          then
                            Some
                              ( fields,
                                if key = sname then None
                                else
                                  Some
                                    (String.sub key 0
                                       (String.length key - String.length sname
                                      - 1)) )
                          else None)
                        ctx.imported_structs
                with
                | Some (fields, defining_module) -> (
                    match
                      List.find_opt
                        (fun (f : Hir.field) -> f.fname = id.name)
                        fields
                    with
                    | Some { Hir.fvis = Hir.Private; _ }
                      when (String.contains sname '$'
                           || not
                                (List.exists
                                   (fun (n, _, _) -> n = sname)
                                   ctx.decls.structs))
                           && not
                                (match defining_module with
                                | Some m -> T.is_same_package ctx m
                                | None -> (
                                    (* Generated instantiation of an
                                       imported type: private and
                                       unmarked fields belong to
                                       the defining package. *)
                                    match
                                      T.imported_instantiation_hash sname
                                    with
                                    | Some hash -> T.in_instantiation ctx hash
                                    | None -> false)) ->
                        let display =
                          match String.split_on_char '$' sname with
                          | base :: _ -> base
                          | [] -> sname
                        in
                        error ctx "E0202" span
                          ("field `" ^ id.name ^ "` of `" ^ display
                         ^ "` is not `pub`, so it can only be used inside its \
                            own package" ^ accessor_hint sname)
                    | _ -> ())
                | None -> ())
            | _ -> ());
            if List.length !(ctx.diags) > diags_before then Hir.Ty_invalid
            else
              match T.method_ty ctx recv.ety id.name with
              | Some t -> t
              | None -> (
                  match T.enum_variants ctx path with
                  | Some (_, variants)
                    when List.exists (fun v -> v.Hir.vname = id.name) variants
                    ->
                      recv.ety
                  | _ ->
                      error ctx "E0203" span
                        (match method_field_message ctx recv.ety id with
                        | Some msg -> msg
                        | None ->
                            "type " ^ T.display_ty ctx recv.ety
                            ^ " has no field `" ^ id.name ^ "`");
                      Hir.Ty_invalid))
        | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> (
            let diags_before = List.length !(ctx.diags) in
            (match inner with
            | Hir.Ty_named path -> (
                let fields, defining_module =
                  match T.struct_fields ctx path with
                  | Some f -> (Some f, None)
                  | None -> (
                      match List.rev path with
                      | sname :: _ ->
                          List.find_map
                            (fun (key, fields) ->
                              if String.ends_with ~suffix:("\x00" ^ sname) key
                              then
                                Some
                                  ( Some fields,
                                    Some
                                      (String.sub key 0
                                         (String.length key
                                        - String.length sname - 1)) )
                              else None)
                            ctx.imported_structs
                          |> Option.value ~default:(None, None)
                      | [] -> (None, None))
                in
                match fields with
                | Some fields -> (
                    match
                      List.find_opt
                        (fun (f : Hir.field) -> f.fname = id.name)
                        fields
                    with
                    | Some { Hir.fvis = Hir.Private; _ }
                      when (match List.rev path with
                             | x :: _ -> not (String.contains x '$')
                             | [] -> false)
                           && (not
                                 (List.exists
                                    (fun (n, _, _) ->
                                      n
                                      =
                                      match List.rev path with
                                      | x :: _ -> x
                                      | [] -> "")
                                    ctx.decls.structs))
                           && not
                                (match defining_module with
                                | Some m -> T.is_same_package ctx m
                                | None -> false) ->
                        error ctx "E0202" span
                          ("field `" ^ id.name
                         ^ "` is not `pub`, so it can only be used inside its \
                            own package. Mark the field `pub` if other \
                            packages should use it")
                    | _ -> ())
                | None -> ())
            | _ -> ());
            if List.length !(ctx.diags) > diags_before then Hir.Ty_invalid
            else
              match T.method_ty ctx inner id.name with
              | Some t -> t
              | None ->
                  error ctx "E0203" span
                    (match method_field_message ctx recv.ety id with
                    | Some msg -> msg
                    | None ->
                        "type " ^ T.display_ty ctx recv.ety ^ " has no field `"
                        ^ id.name ^ "`");
                  Hir.Ty_invalid)
        | Hir.Ty_union members ->
            (* Common field of an untagged union: every member is a
               struct/record with this field. Literal discriminant
               fields differ per member, so their type is the union
               of the literals. *)
            let per_member =
              List.map
                (fun m ->
                  match m with
                  | Hir.Ty_named path -> (
                      match T.struct_fields ctx path with
                      | Some fields ->
                          List.find_opt
                            (fun (f : Hir.field) -> f.Hir.fname = id.name)
                            fields
                          |> Option.map (fun (f : Hir.field) -> f.Hir.fty)
                      | None -> None)
                  | Hir.Ty_record fields ->
                      List.find_map
                        (fun (n, ty, _) ->
                          if n = id.name then Some ty else None)
                        fields
                  | _ -> None)
                members
            in
            if members <> [] && List.for_all Option.is_some per_member then
              let tys = List.filter_map Fun.id per_member in
              let dedup =
                List.fold_left
                  (fun acc t ->
                    if List.exists (T.ty_equal t) acc then acc else t :: acc)
                  [] tys
              in
              match dedup with
              | [ single ] -> single
              | many -> Hir.Ty_union (List.rev many)
            else (
              error ctx "E0203" span
                ("type " ^ T.display_ty ctx recv.ety ^ " has no field `"
               ^ id.name
               ^ "`. A field is readable on a union only when every member has \
                  it; narrow first with `is`, a discriminant check, or \
                  `switch`");
              Hir.Ty_invalid)
        | Hir.Ty_invalid | Hir.Ty_never -> Hir.Ty_invalid
        | t -> (
            match T.method_ty ctx t id.name with
            | Some ty -> ty
            | None ->
                error ctx "E0203" span
                  (match method_field_message ctx t id with
                  | Some msg -> msg
                  | None ->
                      "type " ^ T.display_ty ctx t ^ " has no field `" ^ id.name
                      ^ "`");
                Hir.Ty_invalid)
      in
      match recv.ety with
      | Hir.Ty_module "builtin" ->
          mk ty (Hir.Expr_name [ "builtin"; id.name ]) span
      | _ -> mk ty (Hir.Expr_field (recv, id.name)) span)

and check_field ctx env (recv : Ast.expr) (id : Ast.ident) span ~check_expr =
  (* Qualified enum variant / module member written with dots parses as
     field access over a name; route those through name resolution,
     including chains like [x.Color.Green] and [mid.lib2.N]. *)
  let rec flatten (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name path -> Some path
    | Ast.Expr_field (base, field) -> (
        match flatten base with
        | Some path -> Some (path @ [ field ])
        | None -> None)
    | _ -> None
  in
  let enum_variant_method =
    match flatten recv with
    | Some path -> (
        let names = List.map (fun (i : Ast.ident) -> i.name) path in
        match List.rev names with
        | variant :: enum_name :: rest_rev -> (
            let enum_path = List.rev (enum_name :: rest_rev) in
            match T.enum_variants ctx enum_path with
            | Some (_, variants)
              when List.exists
                     (fun (v : Hir.variant) -> v.vname = variant)
                     variants ->
                Some enum_name
            | _ -> None)
        | _ -> None)
    | None -> None
  in
  match enum_variant_method with
  | Some enum_name ->
      error ctx "E0324" span
        ("call `" ^ id.name ^ "` on a `" ^ enum_name
       ^ "` value, not on the variant path");
      mk Hir.Ty_invalid (Hir.Expr_name [ enum_name; id.name ]) span
  | None -> (
      match flatten recv with
      | Some path
        when List.length path >= 2
             && (List.mem (List.hd path).Ast.name ctx.builtin_aliases
                || List.mem_assoc (List.hd path).Ast.name ctx.import_aliases
                ||
                match Name_res.lookup env (List.hd path).Ast.name with
                | Some sym -> (
                    match sym.Name_res.sty with
                    | Hir.Ty_module _ -> true
                    | _ -> false)
                | None -> false) ->
          check_name ctx env (path @ [ id ]) span
      | _ -> (
          match recv.Ast.edesc with
          | Ast.Expr_name path -> (
              let names = path_names path @ [ id.name ] in
              let head = List.hd names in
              if
                List.mem head ctx.builtin_aliases
                || List.mem_assoc head ctx.import_aliases
                || T.is_unimported_stdlib ctx head
                ||
                match Name_res.lookup env head with
                | Some sym -> (
                    match sym.Name_res.sty with
                    | Hir.Ty_module _ -> true
                    | _ -> false)
                | None -> T.enum_variants ctx [ head ] <> None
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
              field_of ctx hrecv id span))
