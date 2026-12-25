(** Literal scanning for the lexer. Pure; no I/O. *)

val scan_number :
  string -> int -> (Token.literal * int, Va_base.Diagnostic.t) result
(** Scan a numeric literal starting at a decimal digit. *)

val scan_string : string -> int -> (int, Va_base.Diagnostic.t) result
(** Scan a double-quoted string literal starting at its opening quote. *)

val scan_raw_string : string -> int -> (int, Va_base.Diagnostic.t) result
(** Scan an r-prefixed raw string literal starting at the r. *)

val scan_fenced_string : string -> int -> (int, Va_base.Diagnostic.t) result
(** Scan a triple-backtick fenced string starting at the opening fence. *)

val scan_char : string -> int -> (int, Va_base.Diagnostic.t) result
(** Scan a single-quoted character literal starting at its opening quote. *)

val normalize_newlines : string -> string
(** Replace CRLF with LF (D-SYN-1). *)
