(** Incremental text synchronization for the language server.

    The server advertises change kind 2 (incremental): each [didChange] carries
    a list of range edits in UTF-16 positions, applied in order to the stored
    document. A change without a range replaces the whole document, which keeps
    full-sync clients working against the same handler. *)

val apply_changes : string -> Driver_lsp_json.json -> string option
(** Apply a [contentChanges] array to the stored text. Positions are clamped to
    the document and a range whose end precedes its start is treated as an
    insertion, so a malformed edit degrades instead of wedging the buffer.
    [None] only when a change carries no text at all; the caller then keeps the
    previous document. *)

val did_open :
  documents:(string * string) list ref ->
  versions:(string * int) list ref ->
  Driver_lsp_json.json ->
  (string * string) option
(** Record an opened document and its version; returns the uri and text to
    publish diagnostics for. *)

val did_change :
  documents:(string * string) list ref ->
  versions:(string * int) list ref ->
  Driver_lsp_json.json ->
  (string * string) option
(** Apply a [didChange] to the stored document. A change whose version is older
    than the stored one is dropped ([None], publish nothing); equal versions
    still apply, since some clients reuse a version and refusing would desync
    worse. *)
