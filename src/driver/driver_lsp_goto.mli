(** Hover, go-to-definition, and go-to-type-definition answers for the language
    server, split out of the dispatch loop. *)

val hover :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  uri:string ->
  string ->
  int ->
  Driver_lsp_json.json
(** Markdown hover for the name at the byte offset, or null. *)

val definition :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  uri:string ->
  string ->
  int ->
  Driver_lsp_json.json
(** Declaration location for the name at the byte offset, or null. An import
    alias jumps to the imported file; an intrinsic has no source declaration and
    answers null on purpose. *)

val type_definition :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  uri:string ->
  string ->
  int ->
  Driver_lsp_json.json
(** Location of the type of the name at the byte offset, or null. *)
