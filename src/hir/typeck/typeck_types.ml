open Typeck_state
module Ast = Va_syntax.Ast

let path_string = String.concat "."

let int_width_of_name = function
  | "i8" -> Some Hir.I8
  | "i16" -> Some Hir.I16
  | "i32" -> Some Hir.I32
  | "i64" -> Some Hir.I64
  | "isize" -> Some Hir.Isize
  | "u8" -> Some Hir.U8
  | "u16" -> Some Hir.U16
  | "u32" -> Some Hir.U32
  | "u64" -> Some Hir.U64
  | "usize" -> Some Hir.Usize
  | _ -> None

let primitive_of_name = function
  | "void" -> Some Hir.Ty_void
  | "never" -> Some Hir.Ty_never
  | "bool" -> Some Hir.Ty_bool
  | "f32" -> Some (Hir.Ty_float 32)
  | "f64" -> Some (Hir.Ty_float 64)
  | "char" -> Some Hir.Ty_char
  | "str" -> Some Hir.Ty_str
  | "error" -> Some Hir.Ty_error
  | "type" -> Some Hir.Ty_type
  | name -> Option.map (fun w -> Hir.Ty_int w) (int_width_of_name name)

let stdlib_modules =
  [
    "builtin";
    "mem";
    "collections";
    "string";
    "fmt";
    "io";
    "fs";
    "math";
    "os";
    "process";
    "time";
    "thread";
    "sync";
    "backdrop";
    "testing";
    "debug";
    "sys";
  ]

let is_stdlib_module name =
  List.mem name stdlib_modules
  ||
  match String.split_on_char '/' name with
  | pkg :: _ :: _ -> List.mem pkg stdlib_modules
  | _ -> false

(* Generic instantiation names carry the defining module identity
   digest. For a split stdlib package that module is an
   implementation module ([mem/src/allocation.va]), not the entry,
   so a package hash check accepts the entry and every
   implementation module of the package known to this compilation. *)
let package_hash_matches ctx pkg hash =
  let digest m = String.sub (Digest.to_hex (Digest.string m)) 0 8 in
  hash = digest pkg
  || List.exists
       (fun (mid, _) ->
         String.starts_with ~prefix:(pkg ^ "/") mid && hash = digest mid)
       ctx.user_modules

let in_stdlib_package ctx pkg =
  ctx.module_name = pkg
  || String.starts_with ~prefix:(pkg ^ "/") ctx.module_name

(* No prelude: a standard library package name resolves only through
   an explicit [@import] alias in this file. Bare [fmt], [io],
   [thread], [builtin], and friends are unknown names, even when the
   package was imported under a different alias. *)
let is_imported_alias ctx name = List.mem_assoc name ctx.import_aliases

let is_unimported_stdlib ctx name =
  List.mem name stdlib_modules && not (is_imported_alias ctx name)

let error_unimported_stdlib ctx span name =
  error ctx "E0200" span
    ("`" ^ name ^ "` is not defined here. Import it first: `const " ^ name
   ^ " = @import(\"" ^ name ^ "\")`")

let normalize_module_id = Typeck_state.normalize_module_id
let module_id_of_alias = Typeck_state.module_id_of_alias
let imported_key = Typeck_state.imported_key
let imported_lookup = Typeck_state.imported_lookup
let imported_lookup_exact = Typeck_state.imported_lookup_exact

let stdlib_error_enums =
  [
    [ "io"; "IoError" ];
    [ "mem"; "AllocError" ];
    [ "fs"; "FsError" ];
    [ "os"; "OsError" ];
    [ "thread"; "PanicError" ];
    [ "backdrop"; "BackdropError" ];
    [ "process"; "ProcessError" ];
  ]

let struct_fields ctx = function
  | [ alias; name ] when List.mem_assoc alias ctx.import_aliases ->
      imported_lookup ctx.imported_structs (module_id_of_alias ctx alias) name
  | [ module_id; name ] -> imported_lookup ctx.imported_structs module_id name
  | [ name ] -> (
      match List.find_opt (fun (n, _, _) -> n = name) ctx.decls.structs with
      | Some (_, fields, _) -> Some fields
      | None -> imported_lookup ctx.imported_structs "" name)
  | _ -> None

let canonical_of ctx module_id =
  Option.value (List.assoc_opt module_id ctx.module_ids) ~default:module_id

(* A generic instantiation keeps its defining module in its name
   ([mutex_state$<module hash>$i64]); its body is that module's code,
   so unmarked members of that module are in scope
   there even though the instantiation lives in the importer. This is
   narrower than same-package: private never leaves the defining
   module, so a sibling module in the same package does not qualify. *)
let is_instantiation_of ctx module_id =
  let digest m = String.sub (Digest.to_hex (Digest.string m)) 0 8 in
  let canonical = canonical_of ctx module_id in
  let segments = String.split_on_char '$' ctx.current_item in
  List.mem (digest canonical) segments
  ||
  match String.split_on_char '/' canonical with
  | pkg :: _ when List.mem pkg stdlib_modules ->
      List.exists
        (fun (mid, _) ->
          String.starts_with ~prefix:(pkg ^ "/") mid
          && List.mem (digest mid) segments)
        ctx.user_modules
  | _ -> false

let is_same_package ctx module_id =
  List.mem module_id ctx.same_package_modules
  || List.mem (canonical_of ctx module_id) ctx.same_package_modules
  || is_instantiation_of ctx module_id
  ||
  let pkg_of m =
    match String.split_on_char '/' m with
    | pkg :: _ when List.mem pkg stdlib_modules -> Some pkg
    | _ -> None
  in
  match (pkg_of ctx.module_name, pkg_of (canonical_of ctx module_id)) with
  | Some a, Some b -> a = b
  | _ -> false

(* Field visibility from another module: private fields never leave the
   defining module; unmarked fields stay inside the defining package.
   A bare [name] path is a struct in this module, so always allowed. *)
(* An imported generic instantiation ([List$<module hash>$i32]) is
   generated into the importer, but its private fields still belong
   to the defining module: only code inside an instantiation of
   that module (its own method bodies) may touch them. *)
let imported_instantiation_hash name =
  match String.split_on_char '$' name with
  | _ :: hash :: _ :: _
    when String.length hash = 8
         && String.for_all
              (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
              hash ->
      Some hash
  | _ -> None

let in_instantiation ctx hash =
  List.mem hash (String.split_on_char '$' ctx.current_item)

(* Diagnostic display with the defining package named: an inferred
   instantiation arrives as a bare mangled segment
   ([List$<module hash>$u8]) whose hash identifies the defining
   module, so render [collections.List(u8)] when that module is one
   this file imports, matching the inlay hint. *)
let display_ty ctx ty =
  let qualifier_of_hash hash =
    let canonicals =
      List.map snd ctx.module_ids @ List.map fst ctx.user_modules
    in
    match
      List.find_opt
        (fun canonical ->
          String.sub (Digest.to_hex (Digest.string canonical)) 0 8 = hash)
        canonicals
    with
    | None -> None
    | Some canonical -> (
        match
          List.find_opt
            (fun (alias, _) -> module_id_of_alias ctx alias = canonical)
            ctx.import_aliases
        with
        | Some (alias, _) -> Some alias
        | None -> (
            match String.split_on_char '/' canonical with
            | pkg :: _ :: _ when is_stdlib_module pkg -> Some pkg
            | _ -> None))
  in
  let rec go = function
    | Hir.Ty_named [ segment ] -> (
        match imported_instantiation_hash segment with
        | Some hash -> (
            match qualifier_of_hash hash with
            | Some qualifier ->
                qualifier ^ "." ^ Hir_pp.ty_to_string (Hir.Ty_named [ segment ])
            | None -> Hir_pp.ty_to_string (Hir.Ty_named [ segment ]))
        | None -> Hir_pp.ty_to_string (Hir.Ty_named [ segment ]))
    | Hir.Ty_optional t -> "?" ^ go t
    | Hir.Ty_pointer t -> "*" ^ go t
    | Hir.Ty_many_pointer t -> "[*]" ^ go t
    | Hir.Ty_slice (t, true) -> "[]const " ^ go t
    | Hir.Ty_slice (t, false) -> "[]" ^ go t
    | Hir.Ty_array (n, t) ->
        "["
        ^ (match n with Some n -> string_of_int n | None -> "?")
        ^ "]" ^ go t
    | Hir.Ty_tuple ts -> "[" ^ String.concat ", " (List.map go ts) ^ "]"
    | Hir.Ty_union ts -> "(" ^ String.concat " | " (List.map go ts) ^ ")"
    | Hir.Ty_error_union (t, []) -> "(" ^ go t ^ " | error)"
    | Hir.Ty_error_union (t, es) ->
        "(" ^ go t ^ " | "
        ^ String.concat " | " (List.map (String.concat ".") es)
        ^ ")"
    | Hir.Ty_join_handle t -> "thread.JoinHandle(" ^ go t ^ ")"
    | t -> Hir_pp.ty_to_string t
  in
  go ty

(* The hash names the defining module. It is an imported
   instantiation only when that module is one this module imports;
   a generic defined here carries this module's own hash, which is
   not in [module_ids], and its private fields are in scope. *)
let is_imported_instantiation ctx name =
  match imported_instantiation_hash name with
  | None -> false
  | Some hash ->
      List.exists
        (fun (_, canonical) ->
          String.sub (Digest.to_hex (Digest.string canonical)) 0 8 = hash)
        ctx.module_ids

let check_field_vis ctx path (field : Hir.field) span =
  match path with
  | [ name ] -> (
      match (imported_instantiation_hash name, field.fvis) with
      | _, Hir.Private
        when match imported_instantiation_hash name with
             | Some hash ->
                 is_imported_instantiation ctx name
                 && not (in_instantiation ctx hash)
             | None ->
                 (* Bare name of an imported type (reached through
                     an entry re-export): its unmarked fields are in
                     scope only inside the defining package. *)
                 (not
                    (List.exists (fun (n, _, _) -> n = name) ctx.decls.structs))
                 && not
                      (List.exists
                         (fun (key, _) ->
                           String.ends_with ~suffix:("\x00" ^ name) key
                           && is_same_package ctx
                                (String.sub key 0
                                   (String.length key - String.length name - 1)))
                         ctx.imported_structs) ->
          error ctx "E0202" span
            ("field `" ^ field.fname
           ^ "` is not `pub`, so it can only be used inside its own package. \
              Use the accessor method if one exists, or mark the field `pub` \
              in its struct if other packages should use it")
      | _ -> ())
  | [ head; _ ] -> (
      let module_id =
        if List.mem_assoc head ctx.import_aliases then
          module_id_of_alias ctx head
        else head
      in
      match field.fvis with
      | Hir.Private
        when (not (is_instantiation_of ctx module_id))
             && not (is_same_package ctx module_id) ->
          let hint =
            match path with
            | [ _; "Allocator" ] ->
                ". An `Allocator` cannot be forged with a struct literal; \
                 build one with `mem.allocator_from_raw` inside `unsafe`, or \
                 take one from a concrete allocator"
            | _ ->
                ". Mark the field `pub` in its struct if other packages should \
                 use it"
          in
          error ctx "E0202" span
            ("field `" ^ field.fname
           ^ "` is not `pub`, so it can only be used inside its own package"
           ^ hint)
      | Hir.Private | Hir.Pub -> ())
  | _ -> ()

let imported_enum ctx module_id name =
  let entries =
    List.map
      (fun (n, is_error, variants, _) -> (n, (is_error, variants)))
      ctx.imported_enums
  in
  imported_lookup entries module_id name

let enum_variants ctx = function
  | [ name ] -> (
      match List.find_opt (fun (n, _, _, _) -> n = name) ctx.decls.enums with
      | Some (_, is_error, variants, _) -> Some (is_error, variants)
      | None -> imported_enum ctx "" name)
  | [ alias; name ] when List.mem_assoc alias ctx.import_aliases ->
      imported_enum ctx (module_id_of_alias ctx alias) name
  | [ module_id; name ] -> imported_enum ctx module_id name
  | _ -> None

let is_error_ty ctx = function
  | Hir.Ty_error -> true
  | Hir.Ty_named path -> (
      List.mem path stdlib_error_enums
      ||
      match enum_variants ctx path with
      | Some (true, _) -> true
      | Some (false, _) | None -> false)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      false

(* Canonical [module; name] path for a written nominal path, following
   re-export chains ([top.m.b.P] -> defining module) and expanding a
   final type alias. Visibility is checked at every step: a private or
   other-package unmarked re-export or type cannot be reached
   through a chain. [None] when the path does not resolve. *)
let reexport_type_path ctx canonical (m : Hir.member) =
  match m.mem_kind with
  | Hir.Member_reexport { target_module; target_name } -> (
      match
        imported_lookup_exact
          (List.map (fun (n, ty, v) -> (n, (ty, v))) ctx.imported_aliases)
          canonical m.mem_name
      with
      | Some (Hir.Ty_named p, _) -> Some p
      | Some _ -> None
      | None -> Some [ target_module; target_name ])
  | _ -> None

let reexport_alias_ty ctx canonical (m : Hir.member) =
  match m.mem_kind with
  | Hir.Member_reexport _ -> (
      match
        imported_lookup_exact
          (List.map (fun (n, ty, v) -> (n, (ty, v))) ctx.imported_aliases)
          canonical m.mem_name
      with
      | Some (ty, _) -> Some ty
      | None -> None)
  | _ -> None

(* Canonical nominal identity for a standard library type is
   [package; name], whichever implementation module defines it.
   Gate tables (must-consume, invalidation, backdrop, race, layout)
   key on that identity; a defining-module path
   ([fs/src/handle.va; File]) would silently miss every table.
   User types keep their defining-module identity, so a user type
   named [File] is never gated as [fs.File]. *)
let normalize_stdlib_path = function
  | [ module_id; name ] -> (
      match String.split_on_char '/' module_id with
      | pkg :: _ :: _ when List.mem pkg stdlib_modules -> [ pkg; name ]
      | _ -> [ module_id; name ])
  | path -> path

let resolve_named_path_checked ctx span names =
  let vis_error member vis literal =
    match vis with
    | Hir.Private when not (is_instantiation_of ctx literal) ->
        error ctx "E0202" span
          ("`" ^ member
         ^ "` is not `pub`, so it can only be used inside its own package. \
            Mark it `pub` if other packages need it");
        true
    | Hir.Private | Hir.Pub -> false
  in
  (* Follow a namespace re-export chain ([mem.heap.Gpa]) from the
     module [literal] names, checking visibility at every step, to
     the defining module and type name. *)
  let rec walk literal = function
    | [ type_name ] -> (
        let canonical = canonical_of ctx literal in
        match List.assoc_opt literal ctx.user_modules with
        | Some members -> (
            match
              List.find_opt
                (fun (m : Hir.member) -> m.mem_name = type_name)
                members
            with
            | Some m -> (
                if vis_error type_name m.mem_vis literal then None
                else
                  match m.mem_kind with
                  | Hir.Member_alias -> (
                      match m.mem_ty with
                      | Hir.Ty_named p -> Some p
                      | _ -> Some [ canonical; type_name ])
                  | Hir.Member_reexport _ -> (
                      match reexport_type_path ctx canonical m with
                      | Some _ as p -> p
                      | None -> Some [ canonical; type_name ])
                  | _ -> Some [ canonical; type_name ])
            | None -> Some [ canonical; type_name ])
        | None -> Some [ canonical; type_name ])
    | member :: more -> (
        match List.assoc_opt literal ctx.user_modules with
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
                } ->
                if vis_error member mem_vis literal then None
                else walk canonical more
            | _ -> None)
        | None -> None)
    | [] -> None
  in
  Option.map normalize_stdlib_path
    (match names with
    | [ name ] -> (
        match
          List.find_opt (fun lr -> lr.lr_name = name) ctx.local_reexports
        with
        | Some lr -> (
            match lr.lr_member.Hir.mem_kind with
            | Hir.Member_alias -> (
                match lr.lr_member.Hir.mem_ty with
                | Hir.Ty_named p -> Some p
                | _ -> None)
            | Hir.Member_struct _ | Hir.Member_enum _ ->
                Some [ lr.lr_module; lr.lr_target ]
            | _ -> None)
        | None -> None)
    | head :: [ type_name ] when String.length head > 0 && head.[0] = '\x00'
      -> (
        (* Internal defining-module reference from a template body. *)
        let canonical = String.sub head 1 (String.length head - 1) in
        match List.assoc_opt canonical ctx.user_modules with
        | Some members -> (
            match
              List.find_opt
                (fun (m : Hir.member) -> m.mem_name = type_name)
                members
            with
            | Some { Hir.mem_kind = Hir.Member_alias; mem_ty; _ } -> (
                match mem_ty with
                | Hir.Ty_named p -> Some p
                | _ -> Some [ canonical; type_name ])
            | Some m -> (
                match reexport_type_path ctx canonical m with
                | Some _ as p -> p
                | None -> Some [ canonical; type_name ])
            | _ -> Some [ canonical; type_name ])
        | None -> Some [ canonical; type_name ])
    | head :: [ type_name ]
      when List.mem_assoc head ctx.user_modules
           && not (List.mem head stdlib_modules) -> (
        (* Canonical module identity produced by generic expansion
         qualifying an imported alias path. Visibility still applies:
         qualifying [mid.lib.Hidden] must not make a private type
         usable. Bare standard library names never take this branch. *)
        match List.assoc_opt head ctx.user_modules with
        | Some members -> (
            match
              List.find_opt
                (fun (m : Hir.member) -> m.mem_name = type_name)
                members
            with
            | Some m
              when m.mem_vis = Hir.Private && not (is_instantiation_of ctx head)
              ->
                error ctx "E0202" span
                  ("`" ^ type_name
                 ^ "` is not `pub`, so it cannot be used outside its package \
                    here. Mark it `pub` there if it should be shared");
                None
            | Some { Hir.mem_kind = Hir.Member_alias; mem_ty; _ } -> (
                match mem_ty with
                | Hir.Ty_named p -> Some p
                | _ -> Some [ head; type_name ])
            | Some m -> (
                match reexport_type_path ctx head m with
                | Some _ as p -> p
                | None -> Some [ head; type_name ])
            | _ -> Some [ head; type_name ])
        | None -> Some [ head; type_name ])
    | head :: (_ :: _ :: _ as rest)
      when String.length head > 0 && head.[0] = '\x00' ->
        (* Internal canonical head with a namespace chain, as
           [qualify_path] produces for [mem.heap.Gpa]: walk the
           re-export chain from the canonical module. *)
        walk (String.sub head 1 (String.length head - 1)) rest
    | alias :: (_ :: _ as rest) when List.mem_assoc alias ctx.namespace_aliases
      ->
        (* Local namespace alias ([const heap = mem.heap]): walk the
           chain from the canonical module it names. *)
        walk (List.assoc alias ctx.namespace_aliases) rest
    | alias :: (_ :: _ as rest) when List.mem_assoc alias ctx.import_aliases ->
        let literal =
          Option.value (List.assoc_opt alias ctx.import_aliases) ~default:alias
        in
        walk literal rest
    | _ -> None)

let resolve_named_path ctx names =
  (* Span-free variant for callers that report their own error; use a
     dummy span only if a visibility error fires. *)
  resolve_named_path_checked ctx Va_base.Span.dummy names

let rec resolve_ty ctx (ty : Ast.ty) : Hir.ty = resolve_ty_seen ctx [] ty

and resolve_ty_seen ctx seen (ty : Ast.ty) : Hir.ty =
  match ty.tdesc with
  | Ast.Ty_name path -> (
      let names = List.map (fun (id : Ast.ident) -> id.name) path in
      match names with
      | [ alias; type_name ]
        when List.assoc_opt alias ctx.import_aliases = Some "mem"
             && List.mem type_name
                  [
                    "Fixed";
                    "Arena";
                    "Gpa";
                    "GpaStats";
                    "DebugAllocator";
                    "DebugConfig";
                    "DebugViolation";
                  ]
             && not (in_stdlib_package ctx "mem") ->
          (* No flat aliases: identity [mem; Gpa] would otherwise
             make [mem.Gpa] silently resolve through the imported
             declaration lists. Name the [mem.heap] spelling. *)
          error ctx "E0320" ty.tspan
            ("module `" ^ alias ^ "` has no type `" ^ type_name
           ^ "`. The allocators live under `" ^ alias ^ ".heap`: write `"
           ^ alias ^ ".heap." ^ type_name ^ "`");
          Hir.Ty_named [ "mem"; type_name ]
      | [ "\x00mem"; type_name ]
        when List.mem type_name
               [
                 "Fixed";
                 "Arena";
                 "Gpa";
                 "GpaStats";
                 "DebugAllocator";
                 "DebugConfig";
                 "DebugViolation";
               ]
             && ty.tspan <> Va_base.Span.dummy
             && not (in_stdlib_package ctx "mem") ->
          (* Generic expansion qualifies a written [mem.Gpa] (any
             alias) to the internal [mem] head. A dummy span marks a
             type rebuilt from HIR (an imported signature), where
             [mem; Gpa] is the legitimate canonical identity. *)
          error ctx "E0320" ty.tspan
            ("module `mem` has no type `" ^ type_name
           ^ "`. The allocators live under `mem.heap`: write `mem.heap."
           ^ type_name ^ "`");
          Hir.Ty_named [ "mem"; type_name ]
      | [ name ] -> (
          match primitive_of_name name with
          | Some t -> t
          | None -> (
              match
                List.find_opt (fun lr -> lr.lr_name = name) ctx.local_reexports
              with
              | Some lr -> (
                  match lr.lr_member.Hir.mem_kind with
                  | Hir.Member_alias -> lr.lr_member.Hir.mem_ty
                  | Hir.Member_struct _ | Hir.Member_enum _ ->
                      Hir.Ty_named
                        (normalize_stdlib_path [ lr.lr_module; lr.lr_target ])
                  | _ ->
                      error ctx "E0320" ty.tspan ("`" ^ name ^ "` is not a type");
                      Hir.Ty_named [ name ])
              | None -> (
                  match List.assoc_opt name ctx.decls.aliases with
                  | Some alias_ty ->
                      if List.mem name seen then (
                        error ctx "E0320" ty.tspan
                          ("cyclic type alias `" ^ name ^ "`");
                        Hir.Ty_invalid)
                      else resolve_ty_seen ctx (name :: seen) alias_ty
                  | None ->
                      if
                        List.exists
                          (fun (n, _, _) -> n = name)
                          ctx.decls.structs
                        || List.exists
                             (fun (n, _, _, _) -> n = name)
                             ctx.decls.enums
                        || List.exists
                             (fun (key, _) ->
                               key = name
                               || String.ends_with ~suffix:("\x00" ^ name) key)
                             ctx.imported_structs
                      then Hir.Ty_named names
                      else (
                        error ctx "E0320" ty.tspan
                          ("unknown type `" ^ name ^ "`");
                        Hir.Ty_named names))))
      | [ "\x00thread"; "JoinHandle" ] ->
          error ctx "E0319" ty.tspan
            "thread.JoinHandle requires a type argument: thread.JoinHandle(T)";
          Hir.Ty_invalid
      | head :: (_ :: _ as _rest)
        when String.length head > 0 && head.[0] = '\x00' -> (
          (* Internal defining-module reference from a template body:
             identity is the canonical module, without the marker. *)
          match resolve_named_path_checked ctx ty.tspan names with
          | Some path -> Hir.Ty_named path
          | None ->
              Hir.Ty_named
                (String.sub head 1 (String.length head - 1) :: List.tl names))
      | alias :: (_ :: _ :: _ as _rest)
        when List.mem_assoc alias ctx.import_aliases -> (
          (* Re-exported type: [mid.lib2.Color] follows member kinds to
             the defining module, whose canonical path is the identity.
             Visibility is checked at every step of the chain. *)
          let before = List.length !(ctx.diags) in
          match resolve_named_path_checked ctx ty.tspan names with
          | Some path -> Hir.Ty_named path
          | None ->
              if List.length !(ctx.diags) = before then
                error ctx "E0320" ty.tspan
                  ("type `" ^ String.concat "." names
                 ^ "` cannot be reached through that path: each step must \
                    re-export a module, and the type must be `pub`. Import the \
                    defining module directly");
              Hir.Ty_named names)
      | [ alias; type_name ]
        when is_imported_alias ctx alias
             && module_id_of_alias ctx alias = "builtin" ->
          if List.mem type_name Typeck_stdlib.builtin_type_names then
            Hir.Ty_named [ "builtin"; type_name ]
          else (
            error ctx "E0320" ty.tspan
              (if type_name = "BuildMode" then
                 "`builtin.BuildMode` does not exist. Use `builtin.Optimize`"
               else
                 "module `builtin` has no type `" ^ type_name
                 ^ "`. The builtin types are: "
                 ^ String.concat ", " Typeck_stdlib.builtin_type_names);
            Hir.Ty_named [ "builtin"; type_name ])
      | [ alias; "JoinHandle" ]
        when is_imported_alias ctx alias
             && module_id_of_alias ctx alias = "thread" ->
          error ctx "E0319" ty.tspan
            "thread.JoinHandle requires a type argument: thread.JoinHandle(T)";
          Hir.Ty_invalid
      | [ head; type_name ]
        when List.mem_assoc head ctx.user_modules
             && (not (List.mem head stdlib_modules))
             && not (List.mem_assoc head ctx.import_aliases) -> (
          (* Canonical module identity from generic expansion qualifying
             an imported path; re-exports and aliases resolve to the
             original declaration. *)
          match
            match List.assoc_opt head ctx.user_modules with
            | Some members -> (
                match
                  List.find_opt
                    (fun (m : Hir.member) -> m.mem_name = type_name)
                    members
                with
                | Some m -> reexport_alias_ty ctx head m
                | None -> None)
            | None -> None
          with
          | Some ty -> ty
          | None -> (
              match resolve_named_path_checked ctx ty.tspan names with
              | Some p -> Hir.Ty_named p
              | None -> Hir.Ty_named names))
      | [ alias; type_name ]
        when List.mem_assoc alias ctx.import_aliases
             && not (is_stdlib_module (module_id_of_alias ctx alias)) -> (
          (* Module-qualified nominal identity: [a.P] is not [b.P] and
             not a local [P], even when the fields happen to match. *)
          let module_id = module_id_of_alias ctx alias in
          let qualified = Hir.Ty_named [ module_id; type_name ] in
          let literal =
            Option.value
              (List.assoc_opt alias ctx.import_aliases)
              ~default:alias
          in
          let member =
            match List.assoc_opt literal ctx.user_modules with
            | Some members ->
                List.find_opt
                  (fun (m : Hir.member) ->
                    m.mem_name = type_name
                    && (m.mem_ty = Hir.Ty_type
                       ||
                       match m.mem_kind with
                       | Hir.Member_alias | Hir.Member_reexport _ -> true
                       | _ -> false))
                  members
            | None -> None
          in
          let private_error () =
            error ctx "E0202" ty.tspan
              ("type `" ^ type_name ^ "` is not `pub` in module `" ^ alias
             ^ "`. Mark it `pub` there if it should be shared")
          in
          match member with
          | Some { Hir.mem_vis = Hir.Private; _ } ->
              private_error ();
              qualified
          | Some m -> (
              match reexport_type_path ctx module_id m with
              | Some p -> Hir.Ty_named p
              | None -> (
                  (* A type alias resolves to its target; structs and enums
                 keep their qualified nominal identity. *)
                  match
                    imported_lookup_exact
                      (List.map
                         (fun (n, t, v) -> (n, (t, v)))
                         ctx.imported_aliases)
                      module_id type_name
                  with
                  | Some (target_ty, _) -> target_ty
                  | None -> qualified))
          | None -> (
              if
                (* No member table (hand-built contexts in tests): fall back
                 to the imported declaration lists. *)
                imported_lookup ctx.imported_structs module_id type_name <> None
                || imported_enum ctx module_id type_name <> None
              then qualified
              else
                match
                  imported_lookup_exact
                    (List.map
                       (fun (n, t, v) -> (n, (t, v)))
                       ctx.imported_aliases)
                    module_id type_name
                with
                | Some (_, Hir.Private) ->
                    private_error ();
                    Hir.Ty_invalid
                | Some (target_ty, _) -> target_ty
                | None ->
                    error ctx "E0320" ty.tspan
                      ("module `" ^ alias ^ "` has no type `" ^ type_name
                     ^ "`. Check the spelling, or define it in that module");
                    qualified))
      | alias :: (_ :: _ as _rest)
        when List.mem_assoc alias ctx.namespace_aliases -> (
          match resolve_named_path_checked ctx ty.tspan names with
          | Some path -> Hir.Ty_named path
          | None -> Hir.Ty_named names)
      | head :: _ when is_unimported_stdlib ctx head ->
          error_unimported_stdlib ctx ty.tspan head;
          Hir.Ty_named names
      | [ alias; type_name ] when is_imported_alias ctx alias ->
          (* Imported stdlib package: canonical identity is the
             package name, whatever alias the source used. *)
          Hir.Ty_named
            (normalize_stdlib_path [ module_id_of_alias ctx alias; type_name ])
      | _ -> Hir.Ty_named names)
  | Ast.Ty_error -> Hir.Ty_error
  | Ast.Ty_optional t -> Hir.Ty_optional (resolve_ty_seen ctx seen t)
  | Ast.Ty_pointer t -> Hir.Ty_pointer (resolve_ty_seen ctx seen t)
  | Ast.Ty_many_pointer t -> Hir.Ty_many_pointer (resolve_ty_seen ctx seen t)
  | Ast.Ty_sentinel_pointer (sentinel, t) ->
      Hir.Ty_sentinel_pointer
        ( Option.map
            (fun (e : Ast.expr) ->
              match e.edesc with Ast.Expr_literal lit -> lit.ltext | _ -> "?")
            sentinel,
          resolve_ty_seen ctx seen t )
  | Ast.Ty_slice (is_const, t) ->
      Hir.Ty_slice (resolve_ty_seen ctx seen t, is_const)
  | Ast.Ty_array (len, t) ->
      let elem = resolve_ty_seen ctx seen t in
      let n =
        match
          Typeck_comptime.eval_result ~consts:ctx.comptime_consts
            ~const_widths:ctx.const_widths ~fns:ctx.comptime_fns len
        with
        | Ok (Typeck_comptime.VInt v) -> (
            (* No element-count cap: the bound is total size in bytes,
               at most [isize] max for the target. *)
            let named_fields path =
              Option.map
                (List.map (fun (f : Hir.field) -> f.Hir.fty))
                (struct_fields ctx path)
            in
            match
              Typeck_array_size.check
                ~ptr_bits:ctx.target.Va_base.Target.ptr_bits ~named_fields
                ~count:v elem
            with
            | Ok n -> Some n
            | Error msg ->
                error ctx "E0318" len.espan msg;
                None)
        | Error reason ->
            (* Length from a comptime parameter is substituted when the
               function is specialized for each call-site value. *)
            let from_param =
              match len.Ast.edesc with
              | Ast.Expr_name [ id ] ->
                  List.mem id.name ctx.current_comptime_params
              | _ -> false
            in
            if not from_param then
              error ctx "E0318" len.espan
                (match reason with
                | Some msg -> "array length cannot be computed: " ^ msg
                | None ->
                    "array length must be a compile-time constant: use a \
                     literal, a `comptime const`, or a comptime parameter");
            None
        | Ok _ ->
            error ctx "E0318" len.espan
              "array length must be a compile-time integer";
            None
      in
      Hir.Ty_array (n, elem)
  | Ast.Ty_tuple ts -> Hir.Ty_tuple (List.map (resolve_ty_seen ctx seen) ts)
  | Ast.Ty_record fields ->
      (* Anonymous record identity is field-set based: canonicalize
         field order so {a, b} and {b, a} are the same type/layout. *)
      Hir.Ty_record
        (List.sort
           (fun (a, _, _) (b, _, _) -> String.compare a b)
           (List.map
              (fun f ->
                let hf = resolve_field ctx f in
                (hf.Hir.fname, hf.Hir.fty, hf.Hir.foptional))
              fields))
  | Ast.Ty_fn sig_ -> Hir.Ty_fn (fn_ty_of_sig ctx sig_)
  | Ast.Ty_union members ->
      let resolved = List.map (resolve_ty_seen ctx seen) members in
      classify_union ctx ty.tspan resolved
  | Ast.Ty_literal lit -> Hir.Ty_literal lit.ltext
  | Ast.Ty_null -> Hir.Ty_null
  | Ast.Ty_applied (path, args) -> (
      let names = List.map (fun (id : Ast.ident) -> id.name) path in
      match (names, args) with
      | [ "vec" ], [ lane_ty; count_ty ] -> (
          let lane = resolve_ty_seen ctx seen lane_ty in
          let count =
            match count_ty.Ast.tdesc with
            | Ast.Ty_literal lit -> int_of_string_opt lit.Ast.ltext
            | _ -> None
          in
          let lane_ok =
            match lane with
            | Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_bool -> true
            | _ -> false
          in
          match count with
          | Some n when n >= 2 && n <= 64 && n land (n - 1) = 0 && lane_ok ->
              Hir.Ty_vec (lane, n)
          | Some n when not (n >= 2 && n <= 64 && n land (n - 1) = 0) ->
              error ctx "E0317" ty.tspan
                (Printf.sprintf
                   "vector lane count must be a power of two between 2 and 64, \
                    got %d"
                   n);
              Hir.Ty_invalid
          | _ ->
              error ctx "E0317" ty.tspan
                "vec lane type must be a numeric scalar or bool, and the lane \
                 count a comptime integer, for example vec(i32, 4)";
              Hir.Ty_invalid)
      | [ "\x00thread"; "JoinHandle" ], [ arg ] ->
          Hir.Ty_join_handle (resolve_ty_seen ctx seen arg)
      | [ alias; "JoinHandle" ], [ arg ]
        when is_imported_alias ctx alias
             && module_id_of_alias ctx alias = "thread" ->
          Hir.Ty_join_handle (resolve_ty_seen ctx seen arg)
      | [ "\x00thread"; "JoinHandle" ], _ ->
          error ctx "E0319" ty.tspan
            "thread.JoinHandle takes exactly one type argument";
          Hir.Ty_invalid
      | [ alias; "JoinHandle" ], _
        when is_imported_alias ctx alias
             && module_id_of_alias ctx alias = "thread" ->
          error ctx "E0319" ty.tspan
            "thread.JoinHandle takes exactly one type argument";
          Hir.Ty_invalid
      | head :: _, _ when is_unimported_stdlib ctx head ->
          error_unimported_stdlib ctx ty.tspan head;
          Hir.Ty_invalid
      | _ ->
          error ctx "E0322" ty.tspan
            ("applied type `" ^ path_string names
           ^ "(...)` is not defined here. Define a type function first, for \
              example `fn " ^ path_string names
           ^ "(T: type): type`, or use a concrete type");
          Hir.Ty_invalid)
  | Ast.Ty_invalid -> Hir.Ty_invalid

and classify_union ctx span members =
  let errors, successes = List.partition (fun t -> is_error_ty ctx t) members in
  match (successes, errors) with
  | [ success ], _ :: _ ->
      let set =
        List.concat_map
          (function
            | Hir.Ty_error -> [] | Hir.Ty_named path -> [ path ] | _ -> [])
          errors
      in
      let universal = List.exists (fun t -> t = Hir.Ty_error) errors in
      Hir.Ty_error_union (success, if universal then [] else set)
  | _, [] -> Hir.Ty_union (dedup_tys members)
  | _ ->
      error ctx "E0300" span
        "error union must have exactly one success type: T | E";
      Hir.Ty_union (dedup_tys members)

and dedup_tys tys =
  List.fold_left
    (fun acc t -> if List.exists (ty_equal t) acc then acc else acc @ [ t ])
    [] tys

and resolve_field ctx (f : Ast.field) : Hir.field =
  let base = resolve_ty ctx f.fty in
  let fty =
    if f.foptional then
      match base with Hir.Ty_optional _ -> base | t -> Hir.Ty_optional t
    else base
  in
  {
    Hir.fname = f.fname.name;
    fvis = (match f.fvis with Ast.Private -> Hir.Private | Ast.Pub -> Hir.Pub);
    fty;
    foptional = f.foptional;
    fspan = f.fspan;
  }

and resolve_param ctx (p : Ast.param) : Hir.param =
  let pname, pty =
    match p.pdesc with
    | Ast.Param_name id ->
        ( Some id.name,
          match p.pty with
          | Some t -> resolve_ty ctx t
          | None ->
              error ctx "E0320" p.pspan
                ("parameter `" ^ id.name ^ "` needs a type annotation");
              Hir.Ty_invalid )
    | Ast.Param_pattern pat ->
        ( None,
          match p.pty with
          | Some t -> resolve_ty ctx t
          | None ->
              error ctx "E0320" p.pspan
                "destructuring parameter needs a type annotation";
              ignore pat;
              Hir.Ty_invalid )
    | Ast.Param_variadic -> (None, Hir.Ty_invalid)
  in
  let pty = if p.prest then Hir.Ty_slice (pty, true) else pty in
  {
    Hir.pname;
    ppattern = None;
    pty;
    prest = p.prest;
    pcomptime = p.pcomptime;
    pcallback = false;
    pspan = p.pspan;
  }

and fn_ty_of_sig ctx (sig_ : Ast.fn_sig) : Hir.fn_ty =
  validate_rest_params ctx sig_.params;
  let params =
    List.filter_map
      (fun (p : Ast.param) ->
        match p.pdesc with
        | Ast.Param_variadic -> None
        | Ast.Param_name _ | Ast.Param_pattern _ ->
            let hp = resolve_param ctx p in
            Some (hp.Hir.pname, hp.Hir.pty, hp.Hir.prest))
      sig_.params
  in
  let variadic =
    List.exists
      (fun (p : Ast.param) -> p.pdesc = Ast.Param_variadic)
      sig_.params
  in
  let ret =
    match sig_.ret with Some t -> resolve_ty ctx t | None -> Hir.Ty_void
  in
  let comptime_params =
    List.filter_map
      (fun (p : Ast.param) ->
        match (p.pcomptime, p.pdesc) with
        | true, Ast.Param_name id -> Some id.name
        | _ -> None)
      sig_.params
  in
  { Hir.params; ret; variadic; comptime_params }

and ty_equal a b =
  match (a, b) with
  | Hir.Ty_void, Hir.Ty_void
  | Hir.Ty_never, Hir.Ty_never
  | Hir.Ty_bool, Hir.Ty_bool
  | Hir.Ty_char, Hir.Ty_char
  | Hir.Ty_str, Hir.Ty_str
  | Hir.Ty_error, Hir.Ty_error
  | Hir.Ty_null, Hir.Ty_null
  | Hir.Ty_type, Hir.Ty_type
  | Hir.Ty_invalid, Hir.Ty_invalid ->
      true
  | Hir.Ty_int x, Hir.Ty_int y -> x = y
  | Hir.Ty_float x, Hir.Ty_float y -> x = y
  | Hir.Ty_named x, Hir.Ty_named y ->
      normalize_stdlib_path x = normalize_stdlib_path y
  | Hir.Ty_optional x, Hir.Ty_optional y -> ty_equal x y
  | Hir.Ty_pointer x, Hir.Ty_pointer y -> ty_equal x y
  | Hir.Ty_many_pointer x, Hir.Ty_many_pointer y -> ty_equal x y
  | Hir.Ty_sentinel_pointer (s1, x), Hir.Ty_sentinel_pointer (s2, y) ->
      s1 = s2 && ty_equal x y
  | Hir.Ty_slice (x, c1), Hir.Ty_slice (y, c2) -> c1 = c2 && ty_equal x y
  | Hir.Ty_array (n1, x), Hir.Ty_array (n2, y) -> n1 = n2 && ty_equal x y
  | Hir.Ty_vec (x, n1), Hir.Ty_vec (y, n2) -> n1 = n2 && ty_equal x y
  | Hir.Ty_tuple xs, Hir.Ty_tuple ys ->
      List.length xs = List.length ys && List.for_all2 ty_equal xs ys
  | Hir.Ty_record xs, Hir.Ty_record ys ->
      List.length xs = List.length ys
      && List.for_all2
           (fun (n1, t1, o1) (n2, t2, o2) ->
             n1 = n2 && o1 = o2 && ty_equal t1 t2)
           xs ys
  | Hir.Ty_fn x, Hir.Ty_fn y ->
      x.Hir.variadic = y.Hir.variadic
      && ty_equal x.Hir.ret y.Hir.ret
      && List.length x.Hir.params = List.length y.Hir.params
      && List.for_all2
           (fun (_, t1, r1) (_, t2, r2) -> r1 = r2 && ty_equal t1 t2)
           x.Hir.params y.Hir.params
  | Hir.Ty_union xs, Hir.Ty_union ys ->
      List.length xs = List.length ys
      && List.for_all (fun x -> List.exists (ty_equal x) ys) xs
  | Hir.Ty_error_union (x, e1), Hir.Ty_error_union (y, e2) ->
      ty_equal x y
      && List.map normalize_stdlib_path e1 = List.map normalize_stdlib_path e2
  | Hir.Ty_join_handle x, Hir.Ty_join_handle y -> ty_equal x y
  | Hir.Ty_literal x, Hir.Ty_literal y -> x = y
  | Hir.Ty_module x, Hir.Ty_module y -> x = y
  | _ -> false

and int_literal_value = Typeck_literal.int_literal_value

(* A partial annotation (tuple destructuring of a list literal) carries
   [Ty_invalid] holes that inference fills in. *)
let rec has_invalid (t : Hir.ty) : bool =
  match t with
  | Hir.Ty_invalid -> true
  | Hir.Ty_optional x
  | Hir.Ty_pointer x
  | Hir.Ty_many_pointer x
  | Hir.Ty_sentinel_pointer (_, x)
  | Hir.Ty_slice (x, _)
  | Hir.Ty_array (_, x)
  | Hir.Ty_vec (x, _)
  | Hir.Ty_range x
  | Hir.Ty_join_handle x ->
      has_invalid x
  | Hir.Ty_tuple xs | Hir.Ty_union xs -> List.exists has_invalid xs
  | Hir.Ty_record fields -> List.exists (fun (_, t, _) -> has_invalid t) fields
  | Hir.Ty_fn f ->
      has_invalid f.Hir.ret
      || List.exists (fun (_, t, _) -> has_invalid t) f.Hir.params
  | Hir.Ty_error_union (x, _) -> has_invalid x
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type ->
      false

let int_literal_fits = Typeck_literal.int_literal_fits
let int_literal_default_width = Typeck_literal.int_literal_default_width
let literal_base_ty = Typeck_literal.literal_base_ty
let is_int = function Hir.Ty_int _ -> true | _ -> false
let is_float = function Hir.Ty_float _ -> true | _ -> false
let is_numeric t = is_int t || is_float t

let error_set_of = function
  | Hir.Ty_error_union (_, set) -> Some set
  | _ -> None

let rec assignable ctx src dst =
  if ty_equal src dst then true
  else
    match (src, dst) with
    | Hir.Ty_never, _ -> true
    | _, Hir.Ty_invalid -> true
    | Hir.Ty_invalid, _ -> true
    | Hir.Ty_null, Hir.Ty_optional _ -> true
    | Hir.Ty_null, Hir.Ty_union members ->
        List.exists (fun m -> assignable ctx src m) members
    | Hir.Ty_optional inner, Hir.Ty_optional inner2 ->
        assignable ctx inner inner2
    | _, Hir.Ty_optional inner -> assignable ctx src inner
    | Hir.Ty_literal text, Hir.Ty_literal text2 -> text = text2
    | Hir.Ty_literal text, Hir.Ty_union members -> (
        List.exists
          (function Hir.Ty_literal t -> t = text | _ -> false)
          members
        ||
        match literal_base_ty text with
        | Some base -> assignable ctx base dst
        | None -> false)
    | Hir.Ty_literal text, Hir.Ty_int width -> (
        int_literal_fits text width
        ||
        match literal_base_ty text with
        | Some base -> assignable ctx base dst
        | None -> false)
    | Hir.Ty_literal text, _ -> (
        match literal_base_ty text with
        | Some base -> assignable ctx base dst
        | None -> false)
    | _, Hir.Ty_union members ->
        List.exists (fun m -> assignable ctx src m) members
    | Hir.Ty_union members, _ ->
        List.for_all (fun m -> assignable ctx m dst) members
    | Hir.Ty_error_union (success, set), Hir.Ty_error_union (success2, set2) ->
        assignable ctx success success2
        && (set2 = []
           || List.for_all
                (fun e ->
                  List.mem (normalize_stdlib_path e)
                    (List.map normalize_stdlib_path set2))
                set)
    | _, Hir.Ty_error_union (success, set) -> (
        assignable ctx src success
        || is_error_ty ctx src
           &&
           match src with
           | Hir.Ty_error -> set = []
           | Hir.Ty_named path ->
               set = []
               || List.mem
                    (normalize_stdlib_path path)
                    (List.map normalize_stdlib_path set)
           | _ -> false)
    | Hir.Ty_slice (elem, false), Hir.Ty_slice (elem2, true) ->
        ty_equal elem elem2
    | Hir.Ty_array (_, elem), Hir.Ty_slice (elem2, _) -> ty_equal elem elem2
    | Hir.Ty_str, Hir.Ty_slice (Hir.Ty_int Hir.U8, true) -> true
    | Hir.Ty_tuple xs, Hir.Ty_tuple ys when List.length xs = List.length ys ->
        List.for_all2 (assignable ctx) xs ys
    | Hir.Ty_named path, Hir.Ty_error -> is_error_ty ctx (Hir.Ty_named path)
    | _ -> false

let rec unify ctx a b =
  if ty_equal a b then Some a
  else if a = Hir.Ty_never then Some b
  else if b = Hir.Ty_never then Some a
  else if assignable ctx a b then Some b
  else if assignable ctx b a then Some a
  else
    match (a, b) with
    | Hir.Ty_error_union (s1, e1), Hir.Ty_error_union (s2, e2) -> (
        match unify ctx s1 s2 with
        | Some s ->
            let set =
              if e1 = [] || e2 = [] then []
              else e1 @ List.filter (fun e -> not (List.mem e e1)) e2
            in
            Some (Hir.Ty_error_union (s, set))
        | None -> None)
    | Hir.Ty_optional x, Hir.Ty_optional y ->
        Option.map (fun t -> Hir.Ty_optional t) (unify ctx x y)
    | Hir.Ty_null, Hir.Ty_optional _ -> Some b
    | Hir.Ty_optional _, Hir.Ty_null -> Some a
    | Hir.Ty_null, t -> Some (Hir.Ty_optional t)
    | t, Hir.Ty_null -> Some (Hir.Ty_optional t)
    | Hir.Ty_optional x, t ->
        Option.map (fun u -> Hir.Ty_optional u) (unify ctx x t)
    | t, Hir.Ty_optional y ->
        Option.map (fun u -> Hir.Ty_optional u) (unify ctx t y)
    | Hir.Ty_error, Hir.Ty_error_union (success, _) ->
        Some (Hir.Ty_error_union (success, []))
    | Hir.Ty_error_union (success, _), Hir.Ty_error ->
        Some (Hir.Ty_error_union (success, []))
    | Hir.Ty_error, t -> Some (Hir.Ty_error_union (t, []))
    | t, Hir.Ty_error -> Some (Hir.Ty_error_union (t, []))
    | Hir.Ty_named p1, Hir.Ty_named p2
      when is_error_ty ctx (Hir.Ty_named p1)
           && is_error_ty ctx (Hir.Ty_named p2) ->
        Some (Hir.Ty_error_union (Hir.Ty_never, [ p1; p2 ]))
    | Hir.Ty_error_union (success, set), Hir.Ty_named path
      when is_error_ty ctx (Hir.Ty_named path) ->
        Some
          (Hir.Ty_error_union
             ( success,
               if set = [] || List.mem path set then set else set @ [ path ] ))
    | Hir.Ty_named path, Hir.Ty_error_union (success, set)
      when is_error_ty ctx (Hir.Ty_named path) ->
        Some
          (Hir.Ty_error_union
             ( success,
               if set = [] || List.mem path set then set else set @ [ path ] ))
    | Hir.Ty_named path, t
      when is_error_ty ctx (Hir.Ty_named path)
           &&
           match t with
           | Hir.Ty_error_union _ | Hir.Ty_error -> false
           | _ -> true ->
        Some (Hir.Ty_error_union (t, [ path ]))
    | t, Hir.Ty_named path
      when is_error_ty ctx (Hir.Ty_named path)
           &&
           match t with
           | Hir.Ty_error_union _ | Hir.Ty_error -> false
           | _ -> true ->
        Some (Hir.Ty_error_union (t, [ path ]))
    | Hir.Ty_tuple xs, Hir.Ty_tuple ys when List.length xs = List.length ys ->
        let rec go acc = function
          | [], [] -> Some (Hir.Ty_tuple (List.rev acc))
          | x :: xr, y :: yr -> (
              match unify ctx x y with
              | Some u -> go (u :: acc) (xr, yr)
              | None -> None)
          | _ -> None
        in
        go [] (xs, ys)
    | _ -> None

let builtin_member_ty = Typeck_stdlib.builtin_member_ty
let module_member_ty = Typeck_stdlib.module_member_ty
let method_ty ctx ty name = Typeck_stdlib.method_ty ~struct_fields ctx ty name

let rec zero_initializable = function
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_fn _ | Hir.Ty_join_handle _ | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_never ->
      false
  | Hir.Ty_optional _ | Hir.Ty_void | Hir.Ty_bool | Hir.Ty_int _
  | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_invalid ->
      true
