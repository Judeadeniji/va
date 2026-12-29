(** Signature help for calls, payload constructors, and intrinsics. *)

val signature_help :
  cache:Driver_lsp_diag.cache ->
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_json.json
(** LSP SignatureHelp for the call enclosing a byte offset, or null when the
    callee is not a known function. The active parameter follows a written
    argument name when there is one. *)
