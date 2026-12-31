module T = Typeck_types

(* [@const_cast(x)] removes constness from the type of [x]. The only
   const form in a VA type today is the read-only slice [[]const T],
   so stripping means turning every [[]const T] in the type into
   [[]T], including ones nested in optionals, arrays, tuples,
   records, unions, error unions, and pointer pointees. A value
   whose type has no read-only slice in it (a plain number, a struct
   copy, an already mutable slice) comes back unchanged: copying it
   cannot mutate the original, so that cast is safe. Stripping a
   read-only slice hands out a writable view of storage that was
   promised read-only, so that cast requires [unsafe], where the
   programmer asserts the underlying storage really is writable.

   A named type keeps its identity, so constness inside its fields
   cannot be stripped by casting the whole value; that is a plain
   error naming the fix (cast the field). The same holds for a
   function type, whose signature is its identity, and for [str],
   which is not a slice: cast [mem.bytes_from_str(s)] instead. *)
let rec contains_const_slice ctx visited = function
  | Hir.Ty_slice (_, true) -> true
  | Hir.Ty_slice (inner, false)
  | Hir.Ty_optional inner
  | Hir.Ty_pointer inner
  | Hir.Ty_many_pointer inner
  | Hir.Ty_sentinel_pointer (_, inner)
  | Hir.Ty_array (_, inner)
  | Hir.Ty_vec (inner, _)
  | Hir.Ty_range inner
  | Hir.Ty_join_handle inner ->
      contains_const_slice ctx visited inner
  | Hir.Ty_tuple tys | Hir.Ty_union tys ->
      List.exists (contains_const_slice ctx visited) tys
  | Hir.Ty_record fields ->
      List.exists (fun (_, t, _) -> contains_const_slice ctx visited t) fields
  | Hir.Ty_error_union (success, _) -> contains_const_slice ctx visited success
  | Hir.Ty_fn fn ->
      List.exists
        (fun (_, t, _) -> contains_const_slice ctx visited t)
        fn.Hir.params
      || contains_const_slice ctx visited fn.Hir.ret
  | Hir.Ty_named path -> (
      if List.mem path visited then false
      else
        let visited = path :: visited in
        match T.struct_fields ctx path with
        | Some fields ->
            List.exists
              (fun (f : Hir.field) ->
                contains_const_slice ctx visited f.Hir.fty)
              fields
        | None -> (
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.exists
                  (fun (v : Hir.variant) ->
                    List.exists
                      (fun (f : Hir.field) ->
                        contains_const_slice ctx visited f.Hir.fty)
                      v.Hir.vpayload)
                  variants
            | None -> false))
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

(* Returns the stripped type, whether anything was stripped, and a
   plain reason when the cast cannot strip what the type contains. *)
let rec strip ctx ty =
  let one inner rebuild =
    let stripped, changed, blocked = strip ctx inner in
    (rebuild stripped, changed, blocked)
  in
  let many tys rebuild =
    let parts = List.map (strip ctx) tys in
    ( rebuild (List.map (fun (t, _, _) -> t) parts),
      List.exists (fun (_, changed, _) -> changed) parts,
      List.find_map (fun (_, _, blocked) -> blocked) parts )
  in
  match ty with
  | Hir.Ty_slice (inner, is_const) ->
      let stripped, changed, blocked = strip ctx inner in
      (Hir.Ty_slice (stripped, false), is_const || changed, blocked)
  | Hir.Ty_optional inner -> one inner (fun t -> Hir.Ty_optional t)
  | Hir.Ty_pointer inner -> one inner (fun t -> Hir.Ty_pointer t)
  | Hir.Ty_many_pointer inner -> one inner (fun t -> Hir.Ty_many_pointer t)
  | Hir.Ty_sentinel_pointer (sentinel, inner) ->
      one inner (fun t -> Hir.Ty_sentinel_pointer (sentinel, t))
  | Hir.Ty_array (len, inner) -> one inner (fun t -> Hir.Ty_array (len, t))
  | Hir.Ty_vec (inner, lanes) -> one inner (fun t -> Hir.Ty_vec (t, lanes))
  | Hir.Ty_range inner -> one inner (fun t -> Hir.Ty_range t)
  | Hir.Ty_join_handle inner -> one inner (fun t -> Hir.Ty_join_handle t)
  | Hir.Ty_tuple tys -> many tys (fun ts -> Hir.Ty_tuple ts)
  | Hir.Ty_union tys ->
      let stripped, changed, blocked = many tys (fun ts -> Hir.Ty_union ts) in
      let blocked =
        match (blocked, stripped) with
        | None, Hir.Ty_union members
          when List.exists
                 (fun a ->
                   List.exists (fun b -> a != b && T.ty_equal a b) members)
                 members ->
            Some
              "@const_cast would make two members of this union the same type, \
               so the value could no longer say which member it is. Narrow the \
               union first, then cast the narrowed value"
        | _ -> blocked
      in
      (stripped, changed, blocked)
  | Hir.Ty_record fields ->
      let parts =
        List.map
          (fun (name, t, pub) ->
            let stripped, changed, blocked = strip ctx t in
            ((name, stripped, pub), changed, blocked))
          fields
      in
      ( Hir.Ty_record (List.map (fun (f, _, _) -> f) parts),
        List.exists (fun (_, changed, _) -> changed) parts,
        List.find_map (fun (_, _, blocked) -> blocked) parts )
  | Hir.Ty_error_union (success, errors) ->
      one success (fun t -> Hir.Ty_error_union (t, errors))
  | Hir.Ty_named _ when contains_const_slice ctx [] ty ->
      ( ty,
        false,
        Some
          ("@const_cast cannot remove constness from inside "
         ^ Hir_pp.ty_to_string ty
         ^ ", because a named type keeps its fields. Cast the read-only field \
            itself, for example @const_cast(value.field)") )
  | Hir.Ty_fn _ when contains_const_slice ctx [] ty ->
      ( ty,
        false,
        Some
          "@const_cast cannot remove constness from a function type, because \
           the signature is the type. Cast the read-only value the function \
           returns or takes instead" )
  | Hir.Ty_str ->
      ( ty,
        false,
        Some
          "@const_cast does not convert str to bytes. Use \
           mem.bytes_from_str(s) for the read-only []const u8 view, then \
           @const_cast that inside unsafe if the bytes really are writable" )
  | Hir.Ty_void | Hir.Ty_module _ | Hir.Ty_type ->
      ( ty,
        false,
        Some
          ("@const_cast takes a value, got " ^ Hir_pp.ty_to_string ty
         ^ ". It removes constness from a value's type, for example \
            @const_cast(view) where view is []const i32") )
  | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _ | Hir.Ty_char
  | Hir.Ty_named _ | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_invalid ->
      (ty, false, None)

(* The expected type of a [@const_cast] result, with constness put
   back, so the argument is checked in its read-only form: an
   annotation of [[]T] accepts a [[]const T] argument, and a literal
   still widens to the annotated width. *)
let rec expected = function
  | Hir.Ty_slice (inner, _) -> Hir.Ty_slice (expected inner, true)
  | Hir.Ty_optional inner -> Hir.Ty_optional (expected inner)
  | Hir.Ty_pointer inner -> Hir.Ty_pointer (expected inner)
  | Hir.Ty_many_pointer inner -> Hir.Ty_many_pointer (expected inner)
  | Hir.Ty_sentinel_pointer (sentinel, inner) ->
      Hir.Ty_sentinel_pointer (sentinel, expected inner)
  | Hir.Ty_array (len, inner) -> Hir.Ty_array (len, expected inner)
  | Hir.Ty_vec (inner, lanes) -> Hir.Ty_vec (expected inner, lanes)
  | Hir.Ty_range inner -> Hir.Ty_range (expected inner)
  | Hir.Ty_join_handle inner -> Hir.Ty_join_handle (expected inner)
  | Hir.Ty_tuple tys -> Hir.Ty_tuple (List.map expected tys)
  | Hir.Ty_union tys -> Hir.Ty_union (List.map expected tys)
  | Hir.Ty_record fields ->
      Hir.Ty_record
        (List.map (fun (name, t, pub) -> (name, expected t, pub)) fields)
  | Hir.Ty_error_union (success, errors) ->
      Hir.Ty_error_union (expected success, errors)
  | ( Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
    | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_fn _ | Hir.Ty_error
    | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
    | Hir.Ty_invalid ) as ty ->
      ty
