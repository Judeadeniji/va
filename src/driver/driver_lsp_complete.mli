(** Completion and signature help for the language server. *)

val completion :
  cache:Driver_lsp_diag.cache ->
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_json.json list
(** Completion items at a byte offset. Context decides the list: import paths
    inside [@import("...")], intrinsics after [@], members after a dot, and
    otherwise declarations, locals, builtin types, and keyword snippets. *)

val signature_help :
  cache:Driver_lsp_diag.cache ->
  ?roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_json.json
(** LSP SignatureHelp for the call enclosing a byte offset, including intrinsic
    calls, or null when the callee is not a known function. *)
