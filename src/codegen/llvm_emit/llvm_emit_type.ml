open Va_hir
open Va_mir

type ctx = {
  target : Va_base.Target.t;
  decls : Mir.type_decl list;
  mc : Hir.must_consume_decl list;
}

let make ~target (m : Mir.module_) =
  { target; decls = m.Mir.mdecls; mc = m.Mir.mmust_consume }

let ptr_bits ctx = ctx.target.Va_base.Target.ptr_bits

let sanitize s =
  String.map
    (fun c ->
      match c with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '.' | '$' | '-' -> c
      | _ -> '_')
    s

let fn_symbol name = if name = "main" then "main" else "va." ^ sanitize name

(* With a Linux libc linked, the C runtime owns [main] and calls it
   after libc startup; the VA entry moves to [va.main] and the shim
   in Llvm_emit_start provides [main]. Without libc the VA function
   keeps the plain [main] symbol. *)
let fn_symbol_ctx ctx name =
  if
    name = "main"
    && Va_base.Target.uses_libc ctx.target
    && ctx.target.Va_base.Target.os = Va_base.Target.Linux
  then "va.main"
  else fn_symbol name

let decl_name = function
  | Mir.Decl_struct (n, _, _, _) -> n
  | Mir.Decl_enum (n, _, _, _) -> n
  | Mir.Decl_alias (n, _) -> n

(* A type reached through a package entry re-export carries the
   package-qualified path ([fs; File]) while its declaration is keyed
   by the defining module ([fs/src/handle.va; File]). Both name the
   same declaration: match on the type name plus a defining prefix
   that is the package itself or a module inside it. Without this,
   the caller fell back to the unknown-named layout ({ptr, i64})
   while the callee returned the real handle layout, so hosted
   handle returns (fs.open, process.spawn) had mismatched union
   ABIs at the call site. *)
let decl_key_matches path key =
  match (path, String.split_on_char '\x00' key) with
  | [ pkg; name ], [ prefix; decl_name ] ->
      name = decl_name
      && (prefix = pkg || String.starts_with ~prefix:(pkg ^ "/") prefix)
  | _ -> Mir.decl_key path = key

let decl_of ctx path =
  let key = Mir.decl_key path in
  match List.find_opt (fun d -> decl_name d = key) ctx.decls with
  | Some _ as found -> found
  | None -> (
      let matches =
        List.filter (fun d -> decl_key_matches path (decl_name d)) ctx.decls
      in
      match matches with [ only ] -> Some only | _ -> None)

let base_name_of_path path =
  match List.rev path with
  | last :: _ -> (
      match String.index_opt last '$' with
      | Some i -> String.sub last 0 i
      | None -> last)
  | [] -> ""

(* The #[must_consume] declaration for a named type, if any. A
   generic instantiation reached through another generic body
   carries only its mangled name ([List$<digest>$i32]), and a user
   type named in the main module may carry only its plain name,
   with no module identity segment. The finisher names of every
   declaration with that base name are then candidates; the
   finisher function itself is still selected by exact receiver
   type, so a same-named type from another module cannot be
   finished by the wrong function. *)
let annotated_decl_of ctx ty =
  match ty with
  | Hir.Ty_named path ->
      let base = base_name_of_path path in
      let identity = match path with id :: _ -> id | [] -> "" in
      let single_segment = match path with [ _ ] -> true | _ -> false in
      if single_segment then
        match
          List.filter
            (fun (d : Hir.must_consume_decl) ->
              match d.mc_path with
              | [ _; decl_name ] -> decl_name = base
              | _ -> false)
            ctx.mc
        with
        | [] -> None
        | first :: rest ->
            Some
              {
                first with
                Hir.mc_finishers =
                  List.sort_uniq compare
                    (List.concat_map
                       (fun (d : Hir.must_consume_decl) -> d.mc_finishers)
                       (first :: rest));
              }
      else
        List.find_opt
          (fun (d : Hir.must_consume_decl) ->
            match d.mc_path with
            | [ decl_module; decl_name ] ->
                decl_name = base
                && (decl_module = identity
                   || List.exists
                        (fun pkg ->
                          Mir.identity_in_package pkg decl_module
                          && Mir.identity_in_package pkg identity)
                        [
                          "collections";
                          "sync";
                          "fs";
                          "process";
                          "backdrop";
                          "mem";
                          "testing";
                          "thread";
                        ])
            | _ -> false)
          ctx.mc
  | Hir.Ty_join_handle _ ->
      List.find_opt
        (fun (d : Hir.must_consume_decl) ->
          d.mc_path = [ "thread"; "JoinHandle" ])
        ctx.mc
  | _ -> None

(* Must-consume containment for codegen drop and cleanup decisions:
   allocator owners through their identity table until the pinning
   gate, every other handle through its declaration metadata,
   aggregates through their fields. *)
let rec must_consume_ty ctx seen ty =
  Mir.is_must_consume_ty ty
  || annotated_decl_of ctx ty <> None
  ||
  match ty with
  | Hir.Ty_named path -> (
      (not (List.mem path seen))
      &&
      match Mir.decl_fields_reexport ctx.decls path with
      | Some tys -> List.exists (must_consume_ty ctx (path :: seen)) tys
      | None -> false)
  | Hir.Ty_optional inner
  | Hir.Ty_array (_, inner)
  | Hir.Ty_vec (inner, _)
  | Hir.Ty_range inner
  | Hir.Ty_error_union (inner, _) ->
      must_consume_ty ctx seen inner
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      List.exists (must_consume_ty ctx seen) members
  | Hir.Ty_record fields ->
      List.exists (fun (_, t, _) -> must_consume_ty ctx seen t) fields
  | _ -> false

let must_consume_ty ctx ty = must_consume_ty ctx [] ty

(* A sync handle, for runtime drop-helper selection when no finisher
   instantiation is in the program: an annotated type defined by
   the sync package. *)
let is_sync_annotated ctx ty =
  match annotated_decl_of ctx ty with
  | Some d -> (
      match d.mc_path with
      | [ module_id; _ ] -> Mir.identity_in_package "sync" module_id
      | _ -> false)
  | None -> false

let rec resolve_alias ctx ty =
  match ty with
  | Hir.Ty_named path -> (
      match decl_of ctx path with
      | Some (Mir.Decl_alias (_, inner)) -> resolve_alias ctx inner
      | Some _ | None -> ty)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      ty

let struct_fields ctx ty =
  match resolve_alias ctx ty with
  | Hir.Ty_named path -> (
      match decl_of ctx path with
      | Some (Mir.Decl_struct (_, fields, _, _)) -> Some fields
      | Some (Mir.Decl_enum _) | Some (Mir.Decl_alias _) | None -> None)
  | Hir.Ty_record fields ->
      Some
        (List.map
           (fun (fname, fty, foptional) ->
             {
               Hir.fname;
               fvis = Hir.Pub;
               fty;
               foptional;
               fspan = Va_base.Span.dummy;
             })
           fields)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      None

let builtin_variant_names = Hir.builtin_variant_names

let enum_variants ctx ty =
  match resolve_alias ctx ty with
  | Hir.Ty_named path -> (
      match decl_of ctx path with
      | Some (Mir.Decl_enum (_, _, _, variants)) -> Some variants
      | Some (Mir.Decl_struct _) | Some (Mir.Decl_alias _) -> None
      | None ->
          Option.map
            (List.map (fun vname ->
                 {
                   Hir.vname;
                   vpayload = [];
                   vdiscriminant = None;
                   vspan = Va_base.Span.dummy;
                 }))
            (builtin_variant_names path))
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      None

let variant_index ctx ty path =
  match path with
  | [ "$union"; idx ] -> int_of_string idx
  | _ -> (
      let name = match List.rev path with n :: _ -> n | [] -> "" in
      let from_variants variants =
        let rec go i = function
          | [] -> None
          | v :: rest -> if v.Hir.vname = name then Some i else go (i + 1) rest
        in
        go 0 variants
      in
      match enum_variants ctx ty with
      | Some variants -> Option.value (from_variants variants) ~default:0
      | None ->
          (* Dot shorthand / unknown enum: search all enum decls. *)
          let found =
            List.find_map
              (function
                | Mir.Decl_enum (_, _, _, variants) -> from_variants variants
                | Mir.Decl_struct _ | Mir.Decl_alias _ -> None)
              ctx.decls
          in
          Option.value found ~default:0)

(* Global error-union tag base: variants of every error enum get
   distinct tags, so merged sets such as IoError | BackdropError
   stay distinguishable. Absent decl (surface-only contexts) keeps
   the historical base 0. *)
let error_tag_base ctx enum_name =
  let path = String.split_on_char '\x00' enum_name in
  let rec go acc = function
    | [] -> 0
    | Mir.Decl_enum (n, _, true, variants) :: _
      when n = enum_name || decl_key_matches path n ->
        acc
    | Mir.Decl_enum (_, _, true, variants) :: rest ->
        go (acc + List.length variants) rest
    | Mir.Decl_enum (_, _, false, _) :: rest -> go acc rest
    | (Mir.Decl_struct _ | Mir.Decl_alias _) :: rest -> go acc rest
  in
  go 0 ctx.decls

let field_index ctx ty field =
  match ty with
  | Hir.Ty_tuple elems -> (
      match int_of_string_opt field with
      | Some i when i >= 0 && i < List.length elems -> Some i
      | Some _ | None -> None)
  | Hir.Ty_range _ -> None
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_optional _
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_record _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid -> (
      match struct_fields ctx ty with
      | Some fields ->
          let rec go i = function
            | [] -> None
            | f :: rest ->
                if f.Hir.fname = field then Some i else go (i + 1) rest
          in
          go 0 fields
      | None -> None)

let payload_fields ctx ty variant =
  match enum_variants ctx ty with
  | Some variants -> (
      match List.find_opt (fun v -> v.Hir.vname = variant) variants with
      | Some v -> v.Hir.vpayload
      | None -> [])
  | None -> []

let int_width_bits ctx = function
  | Hir.I8 | Hir.U8 -> 8
  | Hir.I16 | Hir.U16 -> 16
  | Hir.I32 | Hir.U32 -> 32
  | Hir.I64 | Hir.U64 -> 64
  | Hir.Isize | Hir.Usize -> ptr_bits ctx

let int_bits ctx ty =
  match resolve_alias ctx ty with
  | Hir.Ty_int w -> Some (int_width_bits ctx w)
  | Hir.Ty_bool -> Some 1
  | Hir.Ty_char -> Some 32
  | Hir.Ty_error -> Some 32
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_float _ | Hir.Ty_str | Hir.Ty_named _
  | Hir.Ty_optional _ | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
  | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_vec _
  | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _
  | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      None

let rec is_signed_int = function
  | Hir.Ty_vec (lane, _) -> is_signed_int lane
  | Hir.Ty_int (Hir.I8 | Hir.I16 | Hir.I32 | Hir.I64 | Hir.Isize) -> true
  | Hir.Ty_int (Hir.U8 | Hir.U16 | Hir.U32 | Hir.U64 | Hir.Usize)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_float _ | Hir.Ty_char
  | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      false

let rec is_float = function
  | Hir.Ty_vec (lane, _) -> is_float lane
  | Hir.Ty_float _ -> true
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_char
  | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      false

let is_void = function
  | Hir.Ty_void | Hir.Ty_never -> true
  | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_str
  | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let align_up n a = if a <= 1 then n else (n + a - 1) / a * a

(* Optional pointers use the null niche: [?*T] is one pointer, with
   address 0 as [null]. Nested optionals are not niches, because the
   inner optional can itself be null. *)
let is_niche_optional ctx ty =
  match resolve_alias ctx ty with
  | Hir.Ty_optional inner -> (
      match resolve_alias ctx inner with
      | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ ->
          true
      | _ -> false)
  | _ -> false

(* Literal types lay out as their base type: string literals as str,
   bool literals as i1, integer/char literals as i32. *)
let literal_base = function
  | Hir.Ty_literal text ->
      if String.length text > 0 && text.[0] = '"' then `Str
      else if text = "true" || text = "false" then `Bool
      else `Int
  | _ -> `Int

let literal_union_base members =
  match members with first :: _ -> literal_base first | [] -> `Int

let rec size_align ctx ty =
  let ptr = ptr_bits ctx / 8 in
  match resolve_alias ctx ty with
  | Hir.Ty_void | Hir.Ty_never -> (0, 1)
  | Hir.Ty_bool -> (1, 1)
  | Hir.Ty_int w ->
      let b = int_width_bits ctx w / 8 in
      (b, b)
  | Hir.Ty_float bits -> (bits / 8, bits / 8)
  | Hir.Ty_char -> (4, 4)
  | Hir.Ty_error -> (4, 4)
  | Hir.Ty_str | Hir.Ty_slice _ | Hir.Ty_fn _ -> (2 * ptr, ptr)
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_null ->
      (ptr, ptr)
  | Hir.Ty_optional inner when is_niche_optional ctx ty -> (ptr, ptr)
  | Hir.Ty_optional inner ->
      let s, a = size_align ctx inner in
      let a = max a 1 in
      (align_up (align_up 1 a + s) a, a)
  | Hir.Ty_error_union (payload, _) ->
      let s, a = size_align ctx payload in
      let a = max a 4 in
      (align_up (align_up 4 a + s) a, a)
  | Hir.Ty_array (Some n, elem) ->
      let s, a = size_align ctx elem in
      (n * align_up s a, a)
  | Hir.Ty_array (None, _) -> (2 * ptr, ptr)
  | Hir.Ty_vec (Hir.Ty_bool, n) -> ((n + 7) / 8, 1)
  | Hir.Ty_vec (lane, n) ->
      let s, _ = size_align ctx lane in
      let size = n * s in
      (size, min size 64)
  | Hir.Ty_tuple elems -> struct_size ctx elems
  | Hir.Ty_range t -> struct_size ctx [ t; t ]
  | Hir.Ty_record fields ->
      struct_size ctx (List.map (fun (_, t, _) -> t) fields)
  | Hir.Ty_union members
    when List.for_all (function Hir.Ty_literal _ -> true | _ -> false) members
    -> (
      match literal_union_base members with
      | `Str -> (2 * ptr, ptr)
      | `Bool -> (1, 1)
      | `Int -> (4, 4))
  | Hir.Ty_union members ->
      let s =
        List.fold_left (fun acc t -> max acc (fst (size_align ctx t))) 0 members
      in
      let a =
        List.fold_left (fun acc t -> max acc (snd (size_align ctx t))) 4 members
      in
      (align_up (align_up 4 a + s) a, a)
  | Hir.Ty_join_handle _ -> (2 * ptr, ptr)
  | Hir.Ty_named path -> (
      match decl_of ctx path with
      | Some (Mir.Decl_struct (_, fields, layout, _)) ->
          let tys = List.map (fun f -> f.Hir.fty) fields in
          if layout.Hir.lpacked then
            ( List.fold_left (fun acc t -> acc + fst (size_align ctx t)) 0 tys,
              Option.value layout.Hir.lalign ~default:1 )
          else
            let size, align = struct_size ctx tys in
            let align =
              match layout.Hir.lalign with
              | Some a -> max align a
              | None -> align
            in
            (align_up size align, align)
      | Some (Mir.Decl_enum (_, _, _, variants)) ->
          let payload =
            List.fold_left
              (fun acc v ->
                max acc
                  (fst
                     (struct_size ctx
                        (List.map (fun f -> f.Hir.fty) v.Hir.vpayload))))
              0 variants
          in
          let a =
            List.fold_left
              (fun acc v ->
                max acc
                  (snd
                     (struct_size ctx
                        (List.map (fun f -> f.Hir.fty) v.Hir.vpayload))))
              4 variants
          in
          (align_up (align_up 4 a + payload) a, a)
      | Some (Mir.Decl_alias (_, inner)) -> size_align ctx inner
      | None -> named_unknown_size ctx path)
  | Hir.Ty_literal _ as t -> (
      match literal_base t with
      | `Str -> (2 * ptr, ptr)
      | `Bool -> (1, 1)
      | `Int -> (4, 4))
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid -> (ptr, ptr)

and struct_size ctx tys =
  let size, align =
    List.fold_left
      (fun (off, al) t ->
        let s, a = size_align ctx t in
        (align_up off a + s, max al a))
      (0, 1) tys
  in
  (align_up size align, align)

and named_unknown_size ctx path =
  let ptr = ptr_bits ctx / 8 in
  match path with
  | [ "builtin"; _ ] -> (4, 4)
  | [ "mem"; "Allocator" ] -> (9 * ptr, ptr)
  | [ "io"; "Reader" ] -> (3 * ptr, ptr)
  | [ "io"; "Writer" ] -> (5 * ptr, ptr)
  | [ "backdrop"; ("Backdrop" | "CancelSource" | "OwnedBackdrop") ] ->
      (2 * ptr, ptr)
  | _ -> (2 * ptr, ptr)

let rec llvm_ty ctx ty =
  let ptr = ptr_bits ctx in
  match resolve_alias ctx ty with
  | Hir.Ty_void | Hir.Ty_never -> "void"
  | Hir.Ty_bool -> "i1"
  | Hir.Ty_int w -> "i" ^ string_of_int (int_width_bits ctx w)
  | Hir.Ty_float 16 -> "half"
  | Hir.Ty_float 32 -> "float"
  | Hir.Ty_float _ -> "double"
  | Hir.Ty_char -> "i32"
  | Hir.Ty_error -> "i32"
  | Hir.Ty_str | Hir.Ty_slice _ -> Printf.sprintf "{ ptr, i%d }" ptr
  | Hir.Ty_fn _ -> "{ ptr, ptr }"
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_null ->
      "ptr"
  | Hir.Ty_optional _ when is_niche_optional ctx ty -> "ptr"
  | Hir.Ty_optional inner ->
      (* Void payloads use an i8 dummy: LLVM forbids void in aggregates. *)
      let inner_ll =
        match inner with
        | Hir.Ty_void | Hir.Ty_never -> "i8"
        | _ -> llvm_ty ctx inner
      in
      Printf.sprintf "{ i1, %s }" inner_ll
  | Hir.Ty_error_union (payload, _) ->
      let payload_ll =
        match payload with
        | Hir.Ty_void | Hir.Ty_never -> "i8"
        | _ -> llvm_ty ctx payload
      in
      Printf.sprintf "{ i32, %s }" payload_ll
  | Hir.Ty_array (Some n, elem) ->
      Printf.sprintf "[%d x %s]" n (llvm_ty ctx elem)
  | Hir.Ty_array (None, _) -> Printf.sprintf "{ ptr, i%d }" ptr
  | Hir.Ty_vec (lane, n) -> Printf.sprintf "<%d x %s>" n (llvm_ty ctx lane)
  | Hir.Ty_tuple elems ->
      "{ " ^ String.concat ", " (List.map (llvm_ty ctx) elems) ^ " }"
  | Hir.Ty_range t ->
      let e = llvm_ty ctx t in
      "{ " ^ e ^ ", " ^ e ^ " }"
  | Hir.Ty_record fields ->
      "{ "
      ^ String.concat ", " (List.map (fun (_, t, _) -> llvm_ty ctx t) fields)
      ^ " }"
  | Hir.Ty_union members
    when List.for_all (function Hir.Ty_literal _ -> true | _ -> false) members
    -> (
      match literal_union_base members with
      | `Str -> Printf.sprintf "{ ptr, i%d }" ptr
      | `Bool -> "i1"
      | `Int -> "i32")
  | Hir.Ty_union members ->
      let s =
        List.fold_left (fun acc t -> max acc (fst (size_align ctx t))) 0 members
      in
      Printf.sprintf "{ i32, [%d x i8] }" s
  | Hir.Ty_join_handle _ -> "{ ptr, ptr }"
  | Hir.Ty_named path -> (
      match decl_of ctx path with
      | Some (Mir.Decl_struct (_, fields, layout, _)) ->
          let inner =
            String.concat ", "
              (List.map (fun f -> llvm_ty ctx f.Hir.fty) fields)
          in
          if layout.Hir.lpacked then "<{ " ^ inner ^ " }>"
          else "{ " ^ inner ^ " }"
      | Some (Mir.Decl_enum (_, _, _, variants)) ->
          let payload =
            List.fold_left
              (fun acc v ->
                max acc
                  (fst
                     (struct_size ctx
                        (List.map (fun f -> f.Hir.fty) v.Hir.vpayload))))
              0 variants
          in
          Printf.sprintf "{ i32, [%d x i8] }" payload
      | Some (Mir.Decl_alias (_, inner)) -> llvm_ty ctx inner
      | None -> (
          match path with
          | [ "builtin"; _ ] -> "{ i32, [0 x i8] }"
          | [ "mem"; "Allocator" ]
          | [ "io"; "Reader" ]
          | [ "io"; "Writer" ]
          | [ "backdrop"; "Backdrop" ]
          | [ "backdrop"; "CancelSource" ]
          | [ "backdrop"; "OwnedBackdrop" ] ->
              "{ ptr, ptr }"
          | _ -> Printf.sprintf "{ ptr, i%d }" ptr))
  | Hir.Ty_literal _ as t -> (
      match literal_base t with
      | `Str -> Printf.sprintf "{ ptr, i%d }" ptr
      | `Bool -> "i1"
      | `Int -> "i32")
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid -> "ptr"

let zero ctx ty =
  match resolve_alias ctx ty with
  | Hir.Ty_void | Hir.Ty_never -> "zeroinitializer"
  | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_char | Hir.Ty_error -> "0"
  | Hir.Ty_float _ -> "0.0"
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      "null"
  | Hir.Ty_literal _ as t -> (
      match literal_base t with
      | `Str -> "zeroinitializer"
      | `Bool | `Int -> "0")
  | Hir.Ty_optional _ when is_niche_optional ctx ty -> "null"
  | Hir.Ty_fn _ | Hir.Ty_str | Hir.Ty_slice _ | Hir.Ty_optional _
  | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_join_handle _ | Hir.Ty_named _ ->
      "zeroinitializer"

let datalayout (t : Va_base.Target.t) =
  match t.arch with
  | Va_base.Target.X86_64 ->
      "e-p:64:64-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
  | Va_base.Target.Aarch64 ->
      "e-p:64:64-i8:8:32-i16:16:32-i64:64-i128:128-n32:64-S128"
  | Va_base.Target.Riscv64 -> "e-p:64:64-i64:64-i128:128-n32:64-S128"
  | Va_base.Target.X86 ->
      "e-p:32:32-p270:32:32-p271:32:32-p272:64:64-i64:64-f80:32-n8:16:32-S128"
  | Va_base.Target.Arm -> "e-p:32:32-i64:64-v128:64:128-a:0:32-n32-S64"
  | Va_base.Target.Wasm32 -> "e-p:32:32-p10:8:8-p20:8:8-i64:64-n32:64-S128"

let field_offset ctx ty field =
  let fields =
    match resolve_alias ctx ty with
    | Hir.Ty_record fields ->
        Some (false, List.map (fun (n, t, _) -> (n, t)) fields)
    | Hir.Ty_named path -> (
        match decl_of ctx path with
        | Some (Mir.Decl_struct (_, fields, layout, _)) ->
            Some
              ( layout.Hir.lpacked,
                List.map (fun f -> (f.Hir.fname, f.Hir.fty)) fields )
        | _ -> None)
    | _ -> None
  in
  match fields with
  | None -> None
  | Some (packed, fields) ->
      let rec go off = function
        | [] -> None
        | (name, t) :: rest ->
            let size, align = size_align ctx t in
            let off = if packed then off else align_up off align in
            if name = field then Some off else go (off + size) rest
      in
      go 0 fields

let frozen_desc_name ty =
  "__va_frozen_desc_"
  ^ String.sub (Digest.to_hex (Digest.string (Hir_pp.ty_to_string ty))) 0 16

let mangled ctx ty =
  match resolve_alias ctx ty with
  | Hir.Ty_vec (lane, n) -> Printf.sprintf "v%d%s" n (llvm_ty ctx lane)
  | _ -> llvm_ty ctx ty
