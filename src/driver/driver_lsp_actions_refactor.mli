(** Refactor code actions, each probed against the compiler before offering. *)

val refactor_actions :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  range:int * int ->
  Driver_lsp_json.json list
(** Add a type annotation or return type from the inferred type, remove a
    redundant annotation (only when the type stays the same without it), extract
    a selected expression into a [const] before its statement, and inline a
    single-use pure binding. Extract function is not offered: the editor cannot
    yet prove free-variable types, mutation, and control flow for a top-level
    function. *)
