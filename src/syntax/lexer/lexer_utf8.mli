open Va_base

(** UTF-8 validation and scalar decoding for the lexer. Pure. *)

val validate : string -> Diagnostic.t list
(** Return all invalid UTF-8 and leading byte-order-mark diagnostics in source
    order (D-SYN-1). *)

val scalar_at : string -> int -> int * int
(** Assume valid UTF-8; return [codepoint, byte_width] at the byte offset. *)
