(** Code actions: quick fixes, refactors, and source.fixAll. *)

val code_actions :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  range:int * int ->
  only:string list ->
  Driver_lsp_json.json list
(** Actions for the byte range, filtered to the requested kinds (empty means
    all). Edits are inline; there is no codeAction/resolve step. *)

val dispatch :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  range:int * int ->
  only:string list ->
  format_source:(string -> string) ->
  Driver_lsp_json.json list
(** Whole codeAction response: manifest quick fixes for [va.toml], otherwise
    quick fixes, refactors, format, and organize imports. *)
