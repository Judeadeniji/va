(** Span-preserving, error-tolerant scanning of [va.toml] buffers.

    Values and validity come from {!Driver_toml}, the tomli port; this layer
    only locates sections, keys, and values in the text so the language server
    can point at them, and keeps working on half-typed documents where the
    strict parser rightly fails. It is not a second TOML parser: anything
    semantic is decided by [Driver_toml.loads] and the manifest resolver. *)

type section = {
  spath : string list;  (** Dotted path, unquoted parts. *)
  sspan : int * int;  (** Whole header, brackets included. *)
  sname_span : int * int;  (** Inside the brackets. *)
}

type entry = {
  esection : string list;  (** Enclosing section path, [] at root. *)
  ekey : string list;  (** Dotted key parts, unquoted. *)
  ekey_span : int * int;
  evalue_span : int * int;
  evalue : string option;
      (** Unquoted value when it is one simple quoted string. *)
  espan : int * int;  (** Whole assignment. *)
}

type document = { sections : section list; entries : entry list }

val scan : string -> document
(** Locate sections and assignments. Tolerates incomplete lines, unterminated
    strings, and multi-line arrays and inline tables. *)

val is_manifest_uri : string -> bool
(** The URI names a file called exactly [va.toml]. *)

type context =
  | In_section_header of string list
      (** Cursor inside [[...]], with parts typed so far. *)
  | Key_position of string list
      (** Cursor where a key goes, in the given section. *)
  | Value_position of entry option * string list
      (** Cursor in a value. The entry is the assignment being edited when one
          is recognizable; the list is its section. *)
  | Elsewhere of string list

val context_at : string -> document -> int -> context
(** Editing context at a byte offset. *)
