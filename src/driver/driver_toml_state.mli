(* TOML values, decode errors, and the mutable parse state.

   Ported from tomli (https://github.com/hukkin/tomli), MIT License,
   Copyright (c) 2021 Taneli Hukkinen. The full license text is in
   [THIRD_PARTY_LICENSES.md] at the repository root. This module maps
   tomli's [Flags], [NestedDict], and [Output] classes from
   [src/tomli/_parser.py], plus the value types tomli returns as
   Python [dict]/[list]/[str]/[int]/[float]/[bool]/[datetime] values. *)

type date = { year : int; month : int; day : int }
type time = { hour : int; minute : int; second : int; microsecond : int }

type datetime =
  | Offset_datetime of date * time * int
    (* date, time, UTC offset in minutes east *)
  | Local_datetime of date * time
  | Local_date of date
  | Local_time of time

type value =
  | String of string
  | Integer of int64
  | Float of float
  | Bool of bool
  | Datetime of datetime
  | Array of value list
  | Table of table

and table = {
  mutable entries : (string * value) list;
  mutable count : int;
  mutable index : (string, value) Hashtbl.t option;
}
(** Insertion-ordered, like a Python [dict], once [finalize] has run. During
    parsing [entries] is newest-first and [index] mirrors it for O(1) lookup;
    replacing a key is a parse error in TOML, so no entry is ever overwritten in
    place. *)

type decode_error = {
  msg : string;
  doc : string;
  pos : int;
  lineno : int;
  colno : int;
}
(** tomli's [TOMLDecodeError]: [msg] is the unformatted message, [doc] the
    document being parsed, [pos] the byte index where parsing failed,
    [lineno]/[colno] the 1-based line and column of [pos]. tomli counts Unicode
    code points; this port counts UTF-8 bytes, which agree on ASCII documents.
*)

exception Decode_error of decode_error

val raise_error : string -> string -> int -> 'a
(** [raise_error msg doc pos] raises [Decode_error] with line and column
    computed from [pos], as tomli's constructor does. *)

val format_error : decode_error -> string
(** ["msg (at line L, column C)"], or ["msg (at end of document)"] when [pos] is
    past the last character. *)

val type_name : value -> string
(** The TOML type name of a value, for manifest diagnostics: ["string"],
    ["integer"], ["float"], ["boolean"], ["datetime"], ["array"], or ["table"].
*)

type key = string list

val find : table -> string -> value option

val key_repr : key -> string
(** Python tuple repr of a key, as in tomli error messages: [('a', 'b')]. *)

(** {1 Flags}

    tomli's [Flags]: marks that map to parsed keys/namespaces. A key is the path
    of table names from the document root. *)

type flags

val frozen : int
(** Marks an immutable namespace (inline array or inline table). *)

val explicit_nest : int
(** Marks a nest that has been explicitly created and can no longer be opened
    using the ["[table]"] syntax. *)

val make_flags : unit -> flags
val flags_add_pending : flags -> key -> int -> unit
val flags_finalize_pending : flags -> unit
val flags_unset_all : flags -> key -> unit
val flags_set : flags -> key -> int -> recursive:bool -> unit
val flags_is : flags -> key -> int -> bool

(** {1 NestedDict and Output} *)

type nested_dict = { dict : table; mutable list_arrays : (table * string) list }

val make_table : unit -> table
val make_nested_dict : unit -> nested_dict
val table_add : table -> string -> value -> unit
val table_mem : table -> string -> bool
val table_find : table -> string -> value option

val finalize : nested_dict -> unit
(** Restore insertion order after parsing; [loads] calls this before returning,
    so callers only ever see ordered [entries]. *)

val get_or_create_nest_from :
  table -> key -> access_lists:bool -> (table, string) result

val get_or_create_nest :
  nested_dict -> key -> access_lists:bool -> (table, string) result
(** [Error _] is tomli's [KeyError "There is no nest behind this key"]. *)

val append_nest_to_list : nested_dict -> key -> (unit, string) result
(** [Error _] is tomli's [KeyError] for a non-list behind the key. *)

type output = { data : nested_dict; flags : flags }

val make_output : unit -> output
