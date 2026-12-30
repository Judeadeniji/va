(* Key, string, array, inline-table, and value parsing.

   Ported from tomli's [src/tomli/_parser.py] (MIT License, Copyright
   (c) 2021 Taneli Hukkinen; see THIRD_PARTY_LICENSES.md): the
   [parse_*] and [skip_*] functions, with the same names in snake
   case, the same error messages, and the same positions. Every
   function takes the source and a byte position and returns the new
   position with the parsed value, or raises
   {!Driver_toml_state.Decode_error}. *)

val max_inline_nesting : int
(** tomli's [MAX_INLINE_NESTING]: 400. *)

val max_key_parts : int
(** tomli's [MAX_KEY_PARTS]: Python's recursion limit, 1000 by default. *)

val toml_ws : char -> bool
val toml_ws_and_newline : char -> bool
val key_initial_chars : char -> bool
val skip_chars : string -> int -> (char -> bool) -> int

val skip_until :
  string -> int -> string -> error_on:(char -> bool) -> error_on_eof:bool -> int

val skip_comment : string -> int -> int
val skip_comments_and_array_ws : string -> int -> int
val parse_key : string -> int -> int * Driver_toml_state.key

val parse_key_value_pair :
  string -> int -> int -> int * Driver_toml_state.key * Driver_toml_state.value
(** [parse_key_value_pair src pos nest_lvl] *)

val parse_value : string -> int -> int -> int * Driver_toml_state.value
(** [parse_value src pos nest_lvl] *)
