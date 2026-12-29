(** Code lenses for the language server: run above [main], run above test and
    bench blocks, and reference counts above declarations.

    Reference counts resolve lazily through [codeLens/resolve], so opening a
    file does not scan the workspace for every declaration. The cache holds
    resolved reference commands until the caller invalidates it on a document
    change. *)

type cache

val create : unit -> cache
val invalidate : cache -> unit

val lenses :
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  Driver_lsp_json.json list
(** Unresolved lenses for one document. Run, test, and bench lenses carry their
    command already; reference lenses carry only [data] naming the declaration,
    and the count is computed on resolve. Every lens carries [data.vaLens]
    ([run], [test], [bench], or [references]) so the client can apply its
    settings. *)

val resolve :
  cache ->
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  Driver_lsp_json.json ->
  Driver_lsp_json.json
(** Fill in a lens command. A lens that already has a command, or whose
    declaration no longer exists, comes back with a command that says so plainly
    rather than a guessed count. *)
