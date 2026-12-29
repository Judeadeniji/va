val max_object_bytes : ptr_bits:int -> int64
(** Maximum size of one object in bytes: [isize] max for the target pointer
    width. *)

val check :
  ptr_bits:int ->
  named_fields:(string list -> Hir.ty list option) ->
  count:int64 ->
  Hir.ty ->
  (int, string) result
(** Validate an array length against the byte-size bound. [named_fields]
    supplies struct field types for named element types when visible. On success
    returns the element count for [Hir.Ty_array]; on failure a plain-language
    diagnostic message. *)
