(** Quick fixes from diagnostics, and the safe subset for source.fixAll. *)

val quick_fixes :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  range:int * int ->
  Driver_lsp_json.json list
(** Fixes for diagnostics overlapping the byte range: unused import, constant,
    parameter, and function; unknown name (typo correction or auto-import);
    missing module import; unknown module member, variant, field, or type typo;
    missing switch arms; missing return value; unreachable statement, arm, and
    self-assignment; dead assignment of a literal or plain read. A diagnostic
    with no honest mechanical fix yields no action. *)

val fix_all :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Driver_lsp_json.json list
(** One source.fixAll action removing every unused import, the safe subset.
    Empty when there is nothing safe to fix. *)
