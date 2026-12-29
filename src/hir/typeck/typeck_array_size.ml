(** Array size bound: an array type is limited by its total size in bytes, not
    by its element count. The maximum object size is [isize] max for the target
    pointer width, so a byte offset into any array fits in a signed
    pointer-sized integer. Element sizes mirror the layout rules in
    [Typeck_layout]; arithmetic saturates instead of overflowing, and a named
    type whose fields are not visible here is treated as at least one byte per
    element, which still bounds the count. *)

let max_object_bytes ~ptr_bits =
  if ptr_bits >= 64 then Int64.max_int
  else Int64.sub (Int64.shift_left 1L (ptr_bits - 1)) 1L

let align_up n a =
  if a <= 1L then n
  else
    let rem = Int64.rem n a in
    if rem = 0L then n
    else
      let bumped = Int64.add n (Int64.sub a rem) in
      if bumped < n then Int64.max_int else bumped

let add_sat a b =
  let s = Int64.add a b in
  if s < a then Int64.max_int else s

let mul_sat a b =
  if a = 0L || b = 0L then 0L
  else if a > Int64.div Int64.max_int b then Int64.max_int
  else Int64.mul a b

(** Size and alignment in bytes, saturating at [Int64.max_int]. [None] when the
    size is not known here (named type without visible fields, module, type,
    invalid). *)
let rec size_align ~ptr_bits ~named_fields seen ty =
  let ptr = Int64.of_int (ptr_bits / 8) in
  let struct_size tys =
    let rec fold off al = function
      | [] -> Some (align_up off al, al)
      | t :: rest -> (
          match size_align ~ptr_bits ~named_fields seen t with
          | Some (s, a) -> fold (add_sat (align_up off a) s) (max al a) rest
          | None -> None)
    in
    fold 0L 1L tys
  in
  match ty with
  | Hir.Ty_void | Hir.Ty_never -> Some (0L, 1L)
  | Hir.Ty_bool -> Some (1L, 1L)
  | Hir.Ty_int w ->
      let bytes =
        match w with
        | Hir.I8 | Hir.U8 -> 1L
        | Hir.I16 | Hir.U16 -> 2L
        | Hir.I32 | Hir.U32 -> 4L
        | Hir.I64 | Hir.U64 -> 8L
        | Hir.Isize | Hir.Usize -> ptr
      in
      Some (bytes, bytes)
  | Hir.Ty_float bits ->
      let bytes = Int64.of_int (bits / 8) in
      Some (bytes, bytes)
  | Hir.Ty_char | Hir.Ty_error -> Some (4L, 4L)
  | Hir.Ty_str | Hir.Ty_slice _ | Hir.Ty_fn _ | Hir.Ty_join_handle _ ->
      Some (Int64.mul 2L ptr, ptr)
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_null ->
      Some (ptr, ptr)
  | Hir.Ty_optional
      (Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _) ->
      Some (ptr, ptr)
  | Hir.Ty_optional inner -> (
      match size_align ~ptr_bits ~named_fields seen inner with
      | Some (s, a) -> Some (align_up (add_sat (align_up 1L a) s) a, a)
      | None -> None)
  | Hir.Ty_error_union (payload, _) -> (
      match size_align ~ptr_bits ~named_fields seen payload with
      | Some (s, a) ->
          let a = max a 4L in
          Some (align_up (add_sat (align_up 4L a) s) a, a)
      | None -> None)
  | Hir.Ty_array (Some n, elem) -> (
      match size_align ~ptr_bits ~named_fields seen elem with
      | Some (s, a) -> Some (mul_sat (Int64.of_int n) (align_up s a), a)
      | None -> None)
  | Hir.Ty_array (None, _) -> Some (Int64.mul 2L ptr, ptr)
  | Hir.Ty_vec (Hir.Ty_bool, n) -> Some (Int64.of_int ((n + 7) / 8), 1L)
  | Hir.Ty_vec (lane, n) -> (
      match size_align ~ptr_bits ~named_fields seen lane with
      | Some (s, _) ->
          let size = mul_sat (Int64.of_int n) s in
          Some (size, min size 64L)
      | None -> None)
  | Hir.Ty_tuple elems -> struct_size elems
  | Hir.Ty_range t -> struct_size [ t; t ]
  | Hir.Ty_record fields -> struct_size (List.map (fun (_, t, _) -> t) fields)
  | Hir.Ty_union members ->
      let rec fold size al = function
        | [] -> Some (align_up (add_sat (align_up 4L al) size) al, al)
        | t :: rest -> (
            match size_align ~ptr_bits ~named_fields seen t with
            | Some (s, a) -> fold (max size s) (max al a) rest
            | None -> None)
      in
      fold 0L 4L members
  | Hir.Ty_named path -> (
      if List.mem path seen then None
      else
        match named_fields path with
        | Some tys ->
            struct_size_with ~ptr_bits ~named_fields (path :: seen) tys
        | None -> None)
  | Hir.Ty_literal _ -> Some (4L, 4L)
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid -> None

and struct_size_with ~ptr_bits ~named_fields seen tys =
  let rec fold off al = function
    | [] -> Some (align_up off al, al)
    | t :: rest -> (
        match size_align ~ptr_bits ~named_fields seen t with
        | Some (s, a) -> fold (add_sat (align_up off a) s) (max al a) rest
        | None -> None)
  in
  fold 0L 1L tys

(** Validate an array length against the byte-size bound. On success returns the
    element count as an [int] for [Hir.Ty_array]. *)
let check ~ptr_bits ~named_fields ~count elem =
  if count < 0L then
    Error
      ("array length " ^ Int64.to_string count
     ^ " is negative: a length must be 0 or more")
  else
    let bound = max_object_bytes ~ptr_bits in
    let stride =
      match size_align ~ptr_bits ~named_fields [] elem with
      | Some (s, a) -> align_up s a
      | None -> 1L
    in
    if stride > 0L && count > Int64.div bound stride then
      Error
        ("array is too large: " ^ Int64.to_string count ^ " elements of "
       ^ Int64.to_string stride
       ^ " bytes each exceed the maximum object size of "
       ^ Int64.to_string bound ^ " bytes")
    else if count > Int64.of_int max_int then
      Error
        ("array is too large: " ^ Int64.to_string count
       ^ " elements exceed the maximum object size of " ^ Int64.to_string bound
       ^ " bytes")
    else Ok (Int64.to_int count)
