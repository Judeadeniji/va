(** Semantic tokens for the language server, classified from the lexer token
    stream plus declaration information from the recovered AST. *)

val token_types : string list
(** Legend order shared with the editor client. *)

val token_modifiers : string list
val legend_json : Driver_lsp_json.json

type cache
(** Last full response per document, for delta requests. *)

val create_cache : unit -> cache

val forget : cache -> uri:string -> unit
(** Drop a closed document's cached response. *)

val full :
  cache -> uri:string -> Va_base.Target.t -> string -> Driver_lsp_json.json
(** LSP SemanticTokens value with delta-encoded data and a result id the client
    can name in a later delta request. Tokens are sorted, non-overlapping, and
    split at line boundaries. *)

val range :
  uri:string -> Va_base.Target.t -> string -> int * int -> Driver_lsp_json.json
(** Tokens overlapping the byte range, encoded the same way as [full]: the first
    token carries its absolute line and column. *)

val full_delta :
  cache ->
  uri:string ->
  previous_result_id:string ->
  Va_base.Target.t ->
  string ->
  Driver_lsp_json.json
(** SemanticTokensDelta when [previous_result_id] names the cached response for
    this document: one edit whose application to the previous data yields
    exactly the new full data. An unknown or stale id gets the full array
    instead, as the protocol allows. *)
