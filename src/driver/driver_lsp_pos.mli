(** LSP position conversion. Source text is UTF-8 bytes; LSP positions are
    (line, UTF-16 code unit) pairs. Every conversion between the two goes
    through this module so non-ASCII text stays correct. *)

val offset_of_position : string -> int -> int -> int
(** [offset_of_position text line character] is the byte offset of the LSP
    position, clamped to the text and to a code point boundary. *)

val position_of_offset : string -> int -> int * int
(** [position_of_offset text offset] is the (line, UTF-16 character) pair for a
    byte offset. *)

type line_index
(** Line-start index for converting many offsets in one document without
    rescanning from byte zero for each one. *)

val line_index_of_text : string -> line_index
val position_of_offset_indexed : line_index -> int -> int * int
val range_json_indexed : line_index -> int -> int -> Driver_lsp_json.json

val utf16_length : string -> int -> int -> int
(** UTF-16 code units in [text] between two byte offsets on one line. *)

val range_json : string -> int -> int -> Driver_lsp_json.json
(** LSP Range for a byte span in [text]. *)

val position_json : string -> int -> Driver_lsp_json.json
val is_word_char : char -> bool

val word_at : string -> int -> (string * int * int) option
(** Identifier at or just before a byte offset, with its byte span. *)

val chain_before : string -> int -> string list * int
(** Dotted identifier chain ending at or before [offset], for example
    [["fmt"; "println"]] for a cursor inside [println], plus the byte offset
    where the chain starts. A trailing dot with no member yet yields the
    receiver chain only. *)

val line_bounds : string -> int -> int * int
(** Byte offsets of the start and end (excluding the newline) of the line
    containing an offset. *)

val path_of_uri : string -> string
(** Filesystem path for a [file://] URI, percent-decoded. A Windows drive URI
    ([file:///c%3A/path]) becomes [c:/path]. Non-file URIs pass through
    unchanged. *)

val normalize_path : string -> string
(** Collapse [.] and [..] segments and unify separators, so two spellings of one
    file compare equal. *)

val uri_of_path : string -> string
(** [file://] URI for a filesystem path, percent-encoded, with [.] and [..]
    segments collapsed so the URI spells the file the way the editor already has
    it open. *)

val workspace_roots_of_params : Driver_lsp_json.json -> string list
(** Workspace root paths from initialize params: [rootUri], the legacy
    [rootPath], and [workspaceFolders]. Non-file URIs are dropped. *)

val apply_workspace_folder_change :
  string list -> Driver_lsp_json.json -> string list
(** Roots after a [workspace/didChangeWorkspaceFolders] notification: added
    folders join, removed folders leave, non-file URIs drop. *)
