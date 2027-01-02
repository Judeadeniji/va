open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

type verdict = Valid | Invalid of string | Unknown

let ty_name ty = Hir_pp.ty_to_string ty
let invalid fmt = Printf.ksprintf (fun s -> Invalid s) fmt

(* First invalid verdict wins, with the field path prepended by the
   caller; [Unknown] propagates only when nothing is invalid. *)
let all_verdicts verdicts =
  List.fold_left
    (fun acc v ->
      match (acc, v) with
      | Invalid _, _ -> acc
      | _, Invalid _ -> v
      | Unknown, _ -> Unknown
      | Valid, Unknown -> Unknown
      | Valid, Valid -> Valid)
    Valid verdicts

let field_verdicts classify fields =
  all_verdicts
    (List.map
       (fun (f : Hir.field) ->
         match classify f.Hir.fty with
         | Invalid reason ->
             Invalid (Printf.sprintf "field `%s`: %s" f.Hir.fname reason)
         | (Valid | Unknown) as v -> v)
       fields)

let record_verdicts classify fields =
  all_verdicts
    (List.map
       (fun (name, ty, _optional) ->
         match classify ty with
         | Invalid reason ->
             Invalid (Printf.sprintf "field `%s`: %s" name reason)
         | (Valid | Unknown) as v -> v)
       fields)

(* Resolve a named type through aliases. [None] when the name is a
   struct, enum, or unknown; the caller decides. *)
let alias_target ctx path =
  let scratch = { ctx with diags = ref [] } in
  match path with
  | [ name ] -> (
      match List.assoc_opt name ctx.decls.aliases with
      | Some ast_ty -> Some (T.resolve_ty scratch ast_ty)
      | None -> (
          match
            imported_lookup_exact
              (List.map (fun (n, t, _) -> (n, t)) ctx.imported_aliases)
              "" name
          with
          | Some _ as found -> found
          | None -> None))
  | [ module_id; name ] ->
      imported_lookup_exact
        (List.map (fun (n, t, _) -> (n, t)) ctx.imported_aliases)
        (module_id_of_alias ctx module_id)
        name
  | _ -> None

let strip_internal segment =
  if String.length segment > 0 && segment.[0] = '\x00' then
    String.sub segment 1 (String.length segment - 1)
  else segment

(* Canonical defining-module identity for a standard library
   package: the entry module carries the package name itself ([mem]),
   an implementation module carries its package-relative path
   ([mem/src/allocation.va]), a template body reference prefixes that
   identity with a NUL byte, and a generic instantiation segment
   spells it [.mem.<hash>]. User modules carry a realpath identity, so
   a module that merely lives at a [mem]-shaped path has a different
   identity and is not [mem]. *)
let identity_in_package package identity =
  let identity = strip_internal identity in
  identity = package
  || String.starts_with ~prefix:(package ^ "/") identity
  || String.starts_with ~prefix:("." ^ package ^ ".") identity

(* Whether [segment] names a module of the standard library package
   [expected]. The segment may be a canonical identity itself
   (internal [\x00]-prefixed from template expansion, or bare in a
   named type) or an import alias, which [module_id_of_alias]
   resolves through the import literal to the canonical identity the
   driver supplied. Resolving first means an alias spelled like the
   package but bound to a user module does not match. *)
let segment_is_module ctx expected segment =
  identity_in_package expected (module_id_of_alias ctx segment)

let head_is_module ctx env expected head =
  segment_is_module ctx expected head
  ||
  match Name_res.lookup env head with
  | Some sym -> (
      match sym.Name_res.sty with
      | Hir.Ty_module identity -> identity_in_package expected identity
      | _ -> false)
  | None -> false

(* Generic instantiation names carry the digest of the defining
   module identity ([free_slice$<hash>$i64]). The hash names a module
   of [package] when it is the digest of a known module identity in
   that package: this module, an imported module, or the package
   entry identity itself. *)
let hash_in_package ctx package hash =
  let identities =
    package :: ctx.module_name
    :: (List.map fst ctx.user_modules @ List.map snd ctx.module_ids)
  in
  List.exists
    (fun identity ->
      identity_in_package package identity
      && hash = String.sub (Digest.to_hex (Digest.string identity)) 0 8)
    identities

(* Discriminant values in declaration order: explicit values reset
   the sequence, later variants auto-increment. [None] for a variant
   whose explicit discriminant is not a plain integer literal. *)
let discriminant_values variants =
  let value_of (v : Hir.variant) =
    match v.Hir.vdiscriminant with
    | None -> None
    | Some { Hir.edesc = Hir.Expr_literal (Hir.Lit_int, text); _ } ->
        let text = String.concat "" (String.split_on_char '_' text) in
        Int64.of_string_opt text
    | Some _ -> Some Int64.min_int
  in
  let rec go next = function
    | [] -> []
    | v :: rest ->
        let current =
          match value_of v with
          | Some n when n <> Int64.min_int -> Some n
          | Some _ -> None
          | None -> next
        in
        let following =
          match current with Some n -> Some (Int64.succ n) | None -> None
        in
        current :: go following rest
  in
  go (Some 0L) variants

(* A struct field the current code could not name in a literal also
   cannot be forged or inspected through its representation: zeroing,
   byte reinterpretation, and safe [@bit_cast] would otherwise build
   values the constructor never made (a forged [fs.File] descriptor, a
   null sync token) or expose private state as bytes. Accessibility
   mirrors [Typeck_types.check_field_vis]: private fields belong to
   the defining module (including its generic instantiations),
   unmarked fields to the defining package. *)
let field_accessible ctx path (field : Hir.field) =
  let digest m = String.sub (Digest.to_hex (Digest.string m)) 0 8 in
  let own_module head =
    head = ctx.module_name || T.canonical_of ctx head = ctx.module_name
  in
  match field.Hir.fvis with
  | Hir.Pub -> true
  | Hir.Private -> (
      match path with
      | [ name ] -> (
          match T.imported_instantiation_hash name with
          | Some hash -> (
              T.in_instantiation ctx hash
              || List.exists
                   (fun m -> digest m = hash)
                   (ctx.module_name :: ctx.same_package_modules)
              ||
              match String.split_on_char '/' ctx.module_name with
              | pkg :: _ :: _ -> hash_in_package ctx pkg hash
              | _ -> false)
          | None ->
              List.exists (fun (n, _, _) -> n = name) ctx.decls.structs
              || List.exists
                   (fun (key, _) ->
                     String.ends_with ~suffix:("\x00" ^ name) key
                     && T.is_same_package ctx
                          (String.sub key 0
                             (String.length key - String.length name - 1)))
                   ctx.imported_structs)
      | head :: _ :: _ -> T.is_same_package ctx head || own_module head
      | _ -> false)

let private_field_verdict ctx path ty fields =
  match List.find_opt (fun f -> not (field_accessible ctx path f)) fields with
  | Some field ->
      Some
        (invalid
           "%s has a field that is not accessible here (`%s`), so its \
            representation cannot be forged or inspected from this module; \
            construct it through its constructor instead"
           (ty_name ty) field.Hir.fname)
  | None -> None

(* A concrete generic instantiation whose fields are not visible at
   this classification site cannot be proven forgeable or inspectable:
   [Unknown] is reserved for type parameters, whose concrete type is
   classified at instantiation. The defining module itself (and code
   inside its instantiation) may still classify its own type. *)
let bare_unknown_verdict ctx name ty =
  match T.imported_instantiation_hash name with
  | Some hash
    when (not (T.in_instantiation ctx hash))
         && hash
            <> String.sub (Digest.to_hex (Digest.string ctx.module_name)) 0 8 ->
      invalid
        "%s is a generic instantiation whose fields are not visible \
         here,          so its representation cannot be forged or inspected \
         from this          module; construct it through its constructor \
         instead"
        (ty_name ty)
  | _ -> Unknown

let rec zero_valid_seen ctx seen ty =
  match ty with
  | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_char -> Valid
  | Hir.Ty_str | Hir.Ty_slice _ -> Valid
  | Hir.Ty_optional _ -> Valid
  | Hir.Ty_array (_, elem) -> zero_valid_seen ctx seen elem
  | Hir.Ty_vec (elem, _) -> zero_valid_seen ctx seen elem
  | Hir.Ty_tuple elems ->
      all_verdicts (List.map (zero_valid_seen ctx seen) elems)
  | Hir.Ty_range elem -> zero_valid_seen ctx seen elem
  | Hir.Ty_record fields -> record_verdicts (zero_valid_seen ctx seen) fields
  | Hir.Ty_error_union (payload, _) -> (
      match zero_valid_seen ctx seen payload with
      | Invalid reason ->
          Invalid ("the success value is not zero-valid: " ^ reason)
      | v -> v)
  | Hir.Ty_union members
    when List.for_all (function Hir.Ty_literal _ -> true | _ -> false) members
    ->
      if
        List.exists
          (function Hir.Ty_literal ("0" | "false") -> true | _ -> false)
          members
      then Valid
      else
        invalid "all-zero bytes are not one of the literal values of %s"
          (ty_name ty)
  | Hir.Ty_union (first :: _) -> (
      match zero_valid_seen ctx seen first with
      | Invalid reason ->
          Invalid ("the first union member is not zero-valid: " ^ reason)
      | v -> v)
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ ->
      invalid
        "%s is a non-optional pointer, and all-zero bytes would be a null \
         pointer"
        (ty_name ty)
  | Hir.Ty_fn _ ->
      invalid "%s is a function value, and all-zero bytes are not a function"
        (ty_name ty)
  | Hir.Ty_join_handle _ ->
      invalid "%s is a join handle that must be consumed" (ty_name ty)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_error | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid | Hir.Ty_literal _
  | Hir.Ty_union [] ->
      invalid "%s has no zero value" (ty_name ty)
  | Hir.Ty_named path -> zero_valid_named ctx seen path ty

and zero_valid_named ctx seen path ty =
  if Typeck_must_consume.is_annotated_named ctx path then
    invalid
      "%s is a must-consume handle, and all-zero bytes are not a handle \
       that        was ever acquired; construct it through its constructor and \
       finish it        exactly once"
      (ty_name ty)
  else if List.mem path seen then
    invalid "%s contains itself by value" (ty_name ty)
  else
    let seen = path :: seen in
    match T.struct_fields ctx path with
    | Some fields -> (
        match private_field_verdict ctx path ty fields with
        | Some verdict -> verdict
        | None -> field_verdicts (zero_valid_seen ctx seen) fields)
    | None -> (
        match T.enum_variants ctx path with
        | Some (_is_error, variants) -> (
            let values = discriminant_values variants in
            let zero_variant =
              List.find_opt
                (fun (_, value) -> value = Some 0L)
                (List.combine variants values)
            in
            match zero_variant with
            | Some (variant, _) -> (
                match
                  private_field_verdict ctx path ty variant.Hir.vpayload
                with
                | Some verdict -> verdict
                | None ->
                    field_verdicts (zero_valid_seen ctx seen)
                      variant.Hir.vpayload)
            | None ->
                if List.exists (fun v -> v = None) values then
                  invalid
                    "%s has no variant with a known discriminant of 0, so \
                     all-zero bytes may not be a valid variant"
                    (ty_name ty)
                else
                  invalid
                    "%s has no variant with discriminant 0, so all-zero bytes \
                     are not a valid variant"
                    (ty_name ty))
        | None -> (
            match alias_target ctx path with
            | Some target -> zero_valid_seen ctx seen target
            | None -> (
                match Hir.builtin_variant_names path with
                | Some _ -> Valid
                | None -> (
                    match path with
                    | [ name ] -> bare_unknown_verdict ctx name ty
                    | [ "mem"; "Allocator" ]
                    | [ "io"; "Reader" ]
                    | [ "io"; "Writer" ]
                    | [ "backdrop"; "Backdrop" ]
                    | [ "backdrop"; ("CancelSource" | "OwnedBackdrop") ] ->
                        invalid
                          "%s is a vtable value, and all-zero bytes are not a \
                           valid one"
                          (ty_name ty)
                    | _ ->
                        invalid
                          "%s is opaque here, so all-zero bytes cannot be \
                           proven to be a valid value"
                          (ty_name ty)))))

let zero_valid ctx ty = zero_valid_seen ctx [] ty

let rec any_bits_seen ctx seen ty =
  match ty with
  | Hir.Ty_int _ | Hir.Ty_float _ -> Valid
  | Hir.Ty_array (_, elem) -> any_bits_seen ctx seen elem
  | Hir.Ty_vec (Hir.Ty_bool, _) -> Valid
  | Hir.Ty_vec (elem, _) -> any_bits_seen ctx seen elem
  | Hir.Ty_tuple elems -> all_verdicts (List.map (any_bits_seen ctx seen) elems)
  | Hir.Ty_range elem -> any_bits_seen ctx seen elem
  | Hir.Ty_record fields -> record_verdicts (any_bits_seen ctx seen) fields
  | Hir.Ty_named path -> any_bits_named ctx seen path ty
  | Hir.Ty_bool -> invalid "bool has only two valid bit patterns, 0 and 1"
  | Hir.Ty_char -> invalid "char must be a valid Unicode scalar value"
  | Hir.Ty_str | Hir.Ty_slice _ ->
      invalid
        "%s is a pointer-plus-length view; arbitrary bytes can forge a \
         dangling view"
        (ty_name ty)
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ ->
      invalid
        "%s is a pointer; arbitrary bytes can forge a dangling or null pointer"
        (ty_name ty)
  | Hir.Ty_fn _ -> invalid "%s is a function value" (ty_name ty)
  | Hir.Ty_optional _ | Hir.Ty_error_union _ | Hir.Ty_union _ ->
      invalid "%s has a tag, and arbitrary bytes can forge an invalid tag"
        (ty_name ty)
  | Hir.Ty_join_handle _ | Hir.Ty_void | Hir.Ty_never | Hir.Ty_error
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid
  | Hir.Ty_literal _ ->
      invalid "not every bit pattern is a valid %s" (ty_name ty)

and any_bits_named ctx seen path ty =
  if List.mem path seen then invalid "%s contains itself by value" (ty_name ty)
  else
    let seen = path :: seen in
    match T.struct_fields ctx path with
    | Some fields -> (
        match private_field_verdict ctx path ty fields with
        | Some verdict -> verdict
        | None -> field_verdicts (any_bits_seen ctx seen) fields)
    | None -> (
        match T.enum_variants ctx path with
        | Some _ ->
            invalid
              "%s is an enum, and arbitrary bytes can forge a discriminant no \
               variant has"
              (ty_name ty)
        | None -> (
            match alias_target ctx path with
            | Some target -> any_bits_seen ctx seen target
            | None -> (
                match path with
                | [ name ] -> bare_unknown_verdict ctx name ty
                | _ ->
                    invalid
                      "%s is opaque here, so arbitrary bytes cannot be proven \
                       to be a valid value"
                      (ty_name ty))))

let any_bits_valid ctx ty = any_bits_seen ctx [] ty

(* Padding: a type has none when its fields lie contiguously and its
   size is exactly the sum of field sizes, recursively. Layout comes
   from the same size/align computation as @size_of. *)
let rec no_padding_seen ctx seen ty =
  let size_of t =
    match Typeck_layout.size_align_of_ty ctx t with
    | Some (size, _align) -> Some size
    | None -> None
  in
  let fields_no_padding tys =
    match size_of ty with
    | None -> Unknown
    | Some total ->
        let sizes = List.map size_of tys in
        if List.exists (fun s -> s = None) sizes then Unknown
        else
          let sum = List.fold_left (fun acc s -> acc + Option.get s) 0 sizes in
          if sum <> total then
            invalid
              "%s contains %d byte(s) of padding, which viewing it as bytes \
               would expose"
              (ty_name ty) (total - sum)
          else all_verdicts (List.map (no_padding_seen ctx seen) tys)
  in
  match ty with
  | Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_bool | Hir.Ty_char -> Valid
  | Hir.Ty_vec _ -> Valid
  | Hir.Ty_array (Some _, elem) -> (
      match (size_of ty, size_of elem) with
      | Some _, Some elem_size -> (
          match Typeck_layout.size_align_of_ty ctx elem with
          | Some (_, elem_align) ->
              let stride =
                if elem_align <= 1 then elem_size
                else (elem_size + elem_align - 1) / elem_align * elem_align
              in
              if stride <> elem_size then
                invalid
                  "%s has padding between elements, which viewing it as bytes \
                   would expose"
                  (ty_name ty)
              else no_padding_seen ctx seen elem
          | None -> Unknown)
      | _ -> Unknown)
  | Hir.Ty_tuple elems -> fields_no_padding elems
  | Hir.Ty_range elem -> fields_no_padding [ elem; elem ]
  | Hir.Ty_record fields ->
      fields_no_padding (List.map (fun (_, t, _) -> t) fields)
  | Hir.Ty_named path -> (
      if List.mem path seen then
        invalid "%s contains itself by value" (ty_name ty)
      else
        let seen = path :: seen in
        match T.struct_fields ctx path with
        | Some fields -> (
            match private_field_verdict ctx path ty fields with
            | Some verdict -> verdict
            | None -> (
                let tys = List.map (fun (f : Hir.field) -> f.Hir.fty) fields in
                match fields_no_padding tys with
                | Valid ->
                    all_verdicts (List.map (no_padding_seen ctx seen) tys)
                | v -> v))
        | None -> (
            match alias_target ctx path with
            | Some target -> no_padding_seen ctx seen target
            | None -> (
                match path with
                | [ name ] -> bare_unknown_verdict ctx name ty
                | _ ->
                    invalid
                      "%s is opaque here, so its padding cannot be proven \
                       absent"
                      (ty_name ty))))
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_str | Hir.Ty_slice _ | Hir.Ty_optional _
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid
  | Hir.Ty_array (None, _) ->
      invalid
        "%s cannot be viewed as bytes without exposing padding or forged \
         internals"
        (ty_name ty)

let no_padding ctx ty = no_padding_seen ctx [] ty

let intrinsic_value ctx name ty =
  let verdict =
    match name with
    | "is_zero_valid" -> zero_valid ctx ty
    | "is_any_bits_valid" -> any_bits_valid ctx ty
    | _ -> Unknown
  in
  verdict = Valid

let type_pred_of_ast ctx name (ast_ty : Ast.ty) =
  let scratch = { ctx with diags = ref [] } in
  let ty = T.resolve_ty scratch ast_ty in
  let verdict =
    match name with
    | "is_zero_valid" -> zero_valid ctx ty
    | "is_any_bits_valid" -> any_bits_valid ctx ty
    | _ -> Unknown
  in
  match verdict with
  | Valid -> Some true
  | Invalid _ -> Some false
  | Unknown -> None

(* Semantic type identity for the compile-time evaluator: aliases
   expand, re-exports name the original declaration, and distinct
   nominal types stay distinct even with identical fields. *)
let type_eq_of_ast ctx (a : Ast.ty) (b : Ast.ty) =
  let scratch = { ctx with diags = ref [] } in
  let ha = T.resolve_ty scratch a in
  let hb = T.resolve_ty scratch b in
  if ha = Hir.Ty_invalid || hb = Hir.Ty_invalid then None
  else Some (T.ty_equal ha hb)

let unsafe_mem_fns =
  [
    "alloc_bytes_uninit";
    "resize_bytes";
    "remap_bytes";
    "free_bytes";
    "alloc_slice_uninit";
    "create_uninit";
    "slice_from_ptr";
    "str_from_bytes_unchecked";
    "bytes_as_slice_unchecked";
    "slice_as_bytes_unchecked";
    "thread_safe_allocator_unchecked";
    "allocator_from_raw";
    "allocator_raw_alloc";
    "allocator_raw_resize";
    "allocator_raw_remap";
    "allocator_raw_free";
    "ptr_from_slice";
    (* Invalidation family: freeing, destroying, and successful
       resize/remap/grow release or move the storage, so every
       alias taken beforehand dies. The compiler cannot track
       copies of a slice, so the unsafe block is the assertion
       that this is the unique owning use and no alias is used
       after. Allocation stays safe; only invalidation is gated. *)
    "free_slice";
    "destroy";
    "free_str";
    "resize_slice";
    "resize_slice_init";
    "remap_slice";
    "remap_slice_init";
    "grow_slice";
    "grow_slice_init";
  ]

let zero_valid_mem_fns =
  [
    "zeroed";
    "zero";
    "alloc_slice";
    "resize_slice";
    "remap_slice";
    "grow_slice";
    "create";
  ]

let any_bits_mem_fns = [ "bytes_as_slice"; "slice_as_bytes" ]

(* The member name when [callee] is a [mem.<member>] call, however
   the mem package was imported or qualified by template expansion. *)
let mem_member ctx env (callee : Ast.expr) =
  let head_is_mem head = head_is_module ctx env "mem" head in
  match callee.Ast.edesc with
  | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ head ]; _ }, member)
    when head_is_mem head.name ->
      Some member.name
  | Ast.Expr_name [ head; member ] when head_is_mem head.name ->
      Some member.name
  | Ast.Expr_name [ ident ] -> (
      (* An instantiated generic from the mem module reaches the
         checker under its mangled name, base$hash$args, where the
         hash is the defining module identity digest. *)
      match String.split_on_char '$' ident.name with
      | base :: hash :: _ :: _
        when T.package_hash_matches ctx "mem" hash
             || hash_in_package ctx "mem" hash ->
          Some base
      | _ -> None)
  | _ -> None

(* Raw vtable construction for io streams is gated like
   [mem.allocator_from_raw]: a mismatched context and function set
   is a contract violation only the unsafe site can assert away. *)
let check_io_call ctx env callee span =
  let head_is_io head = head_is_module ctx env "io" head in
  let member =
    match callee.Ast.edesc with
    | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ head ]; _ }, member)
      when head_is_io head.name ->
        Some member.name
    | Ast.Expr_name [ head; member ] when head_is_io head.name ->
        Some member.name
    | _ -> None
  in
  match member with
  | Some (("reader_from_raw" | "writer_from_raw") as name)
    when ctx.unsafe_depth = 0 ->
      error ctx "E0400" span
        (Printf.sprintf
           "`io.%s` requires an unsafe block: building a stream from raw parts \
            asserts the context matches its functions, which the compiler \
            cannot prove"
           name)
  | _ -> ()

(* [FixedString.on_buf] writes into a caller-provided buffer the caller
   keeps a mutable alias to. Writing through that alias could put
   invalid UTF-8 behind a live [str] view, so construction is an
   unsafe assertion: no writes through the alias while the string
   or a view of it is live, and the buffer outlives them. A
   user-defined [FixedString] type in the current module is not gated. *)
let check_fixed_string_on_buf ctx env callee span =
  if ctx.unsafe_depth > 0 then ()
  else
    let head_is_collections head = head_is_module ctx env "collections" head in
    let is_fixed_string_on_buf =
      match callee.Ast.edesc with
      | Ast.Expr_field
          ( {
              Ast.edesc =
                Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ head ]; _ }, ty);
              _;
            },
            member ) ->
          member.name = "on_buf" && ty.name = "FixedString"
          && head_is_collections head.name
      | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ head ]; _ }, member) ->
          member.name = "on_buf" && head.name = "FixedString"
          && not
               (List.exists
                  (fun (n, _, _) -> n = "FixedString")
                  ctx.decls.structs)
      | Ast.Expr_name [ head; ty; member ] ->
          member.name = "on_buf" && ty.name = "FixedString"
          && head_is_collections head.name
      | Ast.Expr_name [ head; member ] ->
          (* Associated constructors are rewritten to the prefixed
             defining name under an internal module segment before
             this gate runs. *)
          (member.name = "fixed_string_on_buf"
          || member.name = "FixedString$on_buf")
          && head_is_collections head.name
      | _ -> false
    in
    if is_fixed_string_on_buf then
      error ctx "E0400" span
        "`FixedString.on_buf` requires an unsafe block: you keep a mutable \
         alias to the buffer, so you are asserting it is not written through \
         that alias while the string or a `str` view of it is live, and that \
         the buffer outlives them. Use `String.init(alloc)` for storage the \
         string owns"

(* Invalidation methods, by owner type. Reset and deinit release
   or reuse storage that aliases may still point into; the
   compiler cannot track copies, so the unsafe block asserts
   unique owning provenance and no alias use afterwards. A wrong
   assertion is undefined behavior at the unsafe site.
   [fs.File.close], [process.Child.kill], and [process.wait] are
   not in this family: the descriptor and pid fields are private,
   so safe code cannot forge a handle, and must-consume flow
   checking enforces exactly one consuming use. There is no
   unverifiable contract left for an unsafe block to assert, so
   those calls are safe. *)
let invalidation_owners =
  [
    ("mem", "Fixed", [ "reset"; "deinit" ]);
    ("mem", "Arena", [ "reset"; "reset_free"; "deinit" ]);
    ("mem", "Gpa", [ "deinit" ]);
    ("mem", "DebugAllocator", [ "deinit" ]);
    ("testing", "FailingAllocator", [ "deinit" ]);
    ("collections", "List", [ "deinit" ]);
    ("collections", "Map", [ "deinit" ]);
    ("collections", "String", [ "deinit" ]);
  ]

let check_invalidation_method ctx recv_ty method_name span =
  if ctx.unsafe_depth > 0 then ()
  else
    let base_ty =
      match recv_ty with
      | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> inner
      | t -> t
    in
    match base_ty with
    | Hir.Ty_named path -> (
        let last = match List.rev path with x :: _ -> x | [] -> "" in
        let base =
          match String.split_on_char '$' last with b :: _ -> b | [] -> last
        in
        let module_matches expected =
          match path with
          | [ _ ] -> (
              (* A bare name is an imported instantiation
                 ([List$hash$i32]), an imported type, or a type
                 defined in this module. An instantiation matches
                 when its hash is the digest of a defining module in
                 the expected package; a type defined in this module
                 is exempt, since its own module is where the method
                 is defined; any other bare imported type matches as
                 before. *)
              match String.split_on_char '$' last with
              | _ :: hash :: _ -> hash_in_package ctx expected hash
              | _ ->
                  not
                    (List.exists (fun (n, _, _) -> n = last) ctx.decls.structs))
          | identity :: _ :: _ -> segment_is_module ctx expected identity
          | _ -> false
        in
        match
          List.find_opt
            (fun (expected_module, owner, methods) ->
              owner = base
              && List.mem method_name methods
              && module_matches expected_module)
            invalidation_owners
        with
        | Some (_, owner, _) ->
            error ctx "E0400" span
              (Printf.sprintf
                 "`%s.%s()` requires an unsafe block: it invalidates storage \
                  or a handle that aliases may still point into, so you are \
                  asserting this is the unique owning use and no alias taken \
                  beforehand is used afterwards"
                 owner method_name)
        | None -> ())
    | _ -> ()

(* Generic container methods are rewritten to instantiated names
   ([list_deinit$<collections hash>$i64]) before this gate runs, so
   the receiver-type check in [check_invalidation_method] never
   sees them. Gate the instantiated name instead. *)
let check_container_deinit ctx callee span =
  if ctx.unsafe_depth > 0 then ()
  else
    match callee.Ast.edesc with
    | Ast.Expr_name [ id ] -> (
        match String.split_on_char '$' id.name with
        | owner :: "deinit" :: hash :: _
          when T.package_hash_matches ctx "collections" hash
               || hash_in_package ctx "collections" hash
                  && (owner = "List" || owner = "Map") ->
            error ctx "E0400" span
              (Printf.sprintf
                 "`%s.deinit()` requires an unsafe block: it invalidates \
                  storage or a handle that aliases may still point into, so \
                  you are asserting this is the unique owning use and no alias \
                  taken beforehand is used afterwards"
                 owner)
        | _ -> ())
    | _ -> ()

let check_call ctx env callee args span =
  check_io_call ctx env callee span;
  check_fixed_string_on_buf ctx env callee span;
  check_container_deinit ctx callee span;
  match mem_member ctx env callee with
  | None -> ()
  | Some member -> (
      if List.mem member unsafe_mem_fns && ctx.unsafe_depth = 0 then
        error ctx "E0400" span
          (if
             List.mem member
               [
                 "free_slice";
                 "destroy";
                 "free_str";
                 "resize_slice";
                 "resize_slice_init";
                 "remap_slice";
                 "remap_slice_init";
                 "grow_slice";
                 "grow_slice_init";
               ]
           then
             Printf.sprintf
               "`mem.%s` requires an unsafe block: it invalidates the storage, \
                so you are asserting this is the unique owning use, through \
                the matching allocator, and no alias taken beforehand is used \
                afterwards"
               member
           else
             Printf.sprintf
               "`mem.%s` requires an unsafe block: it can expose or release \
                memory the compiler cannot prove initialized or owned"
               member);
      let type_arg =
        match args with
        | { Ast.arg_expr = { Ast.edesc = Ast.Expr_type ast_ty; _ }; _ } :: _ ->
            let scratch = { ctx with diags = ref [] } in
            Some (T.resolve_ty scratch ast_ty)
        | _ -> None
      in
      match type_arg with
      | None -> ()
      | Some ty -> (
          (if List.mem member zero_valid_mem_fns then
             match zero_valid ctx ty with
             | Invalid reason ->
                 error ctx "E0318" span
                   (Printf.sprintf
                      "`mem.%s` needs a type whose all-zero bytes are a valid \
                       value, but %s. Use the `_init` form with an explicit \
                       value, or the unsafe uninitialized form and initialize \
                       before reading"
                      member reason)
             | Valid | Unknown -> ());
          (if List.mem member any_bits_mem_fns then
             match any_bits_valid ctx ty with
             | Invalid reason ->
                 error ctx "E0318" span
                   (Printf.sprintf
                      "`mem.%s` needs a type where every bit pattern is a \
                       valid value, but %s. Use `mem.%s_unchecked` inside an \
                       unsafe block if you can prove the bytes are valid"
                      member reason member)
             | Valid | Unknown -> ());
          if member = "slice_as_bytes" then
            match no_padding ctx ty with
            | Invalid reason ->
                error ctx "E0318" span
                  (Printf.sprintf
                     "`mem.slice_as_bytes` cannot view %s as bytes: %s. Use \
                      `mem.slice_as_bytes_unchecked` inside an unsafe block \
                      only when the padding bytes are initialized"
                     (ty_name ty) reason)
            | Valid | Unknown -> ()))

let is_allocator_ty ctx = function
  | Hir.Ty_named [ head; "Allocator" ] -> segment_is_module ctx "mem" head
  | Hir.Ty_named [ "Allocator" ] ->
      (* A bare Allocator only reaches here through the compiler
         surface table for mem; a user struct of the same name has
         fields of its own and is not gated. *)
      T.struct_fields ctx [ "Allocator" ] = None
  | _ -> false

let check_allocator_field ctx recv_ty field span =
  let base_ty =
    match recv_ty with
    | Hir.Ty_pointer inner | Hir.Ty_many_pointer inner -> inner
    | t -> t
  in
  if
    List.mem field [ "alloc"; "resize"; "remap"; "free" ]
    && is_allocator_ty ctx base_ty
    && ctx.unsafe_depth = 0
  then
    error ctx "E0400" span
      (Printf.sprintf
         "calling the allocator vtable field `%s` requires an unsafe block: \
          the raw vtable hands out uninitialized memory. Use the `mem` \
          helpers, which initialize, or wrap the call in `unsafe`"
         field)

(* Validate a mem generic instantiation, including one reached
   through a user generic wrapper, where the call site no longer
   spells the type argument. *)
let check_instantiation ctx generated_structs member targs span =
  (* Struct instantiations materialized by generic expansion in this
     module (an inline [Entry(i64, i64)] argument) are not in the
     preliminary declarations; without them classification cannot see
     their fields and rejects plain data. *)
  let ctx =
    {
      ctx with
      decls =
        {
          ctx.decls with
          structs =
            List.map
              (fun (name, fields) ->
                ( name,
                  List.map (T.resolve_field { ctx with diags = ref [] }) fields,
                  Hir.Private ))
              generated_structs
            @ ctx.decls.structs;
        };
    }
  in
  let before = !(ctx.diags) in
  (match targs with
  | ast_ty :: _ -> (
      let scratch = { ctx with diags = ref [] } in
      let ty = T.resolve_ty scratch ast_ty in
      (if List.mem member zero_valid_mem_fns then
         match zero_valid ctx ty with
         | Invalid reason ->
             error ctx "E0318" span
               (Printf.sprintf
                  "`mem.%s` needs a type whose all-zero bytes are a valid \
                   value, but %s. Use the `_init` form with an explicit value, \
                   or the unsafe uninitialized form and initialize before \
                   reading"
                  member reason)
         | Valid | Unknown -> ());
      (if List.mem member any_bits_mem_fns then
         match any_bits_valid ctx ty with
         | Invalid reason ->
             error ctx "E0318" span
               (Printf.sprintf
                  "`mem.%s` needs a type where every bit pattern is a valid \
                   value, but %s. Use `mem.%s_unchecked` inside an unsafe \
                   block if you can prove the bytes are valid"
                  member reason member)
         | Valid | Unknown -> ());
      if member = "slice_as_bytes" then
        match no_padding ctx ty with
        | Invalid reason ->
            error ctx "E0318" span
              (Printf.sprintf
                 "`mem.slice_as_bytes` cannot view %s as bytes: %s. Use \
                  `mem.slice_as_bytes_unchecked` inside an unsafe block only \
                  when the padding bytes are initialized"
                 (ty_name ty) reason)
        | Valid | Unknown -> ())
  | [] -> ());
  let diags = !(ctx.diags) in
  ctx.diags := before;
  List.filteri (fun i _ -> i < List.length diags - List.length before) diags
