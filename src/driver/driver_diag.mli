type segment = { seg_file : string; seg_source : string; seg_start : int }
(** Where one selected file's text sits in a concatenated module source, so
    diagnostics map back to that file's path, line, and column. *)

val format_diagnostics :
  ?config:Cli.config ->
  ?file:string ->
  ?source:string ->
  ?segments:segment list ->
  Va_base.Diagnostic.t list ->
  string

val format_import_error :
  ?config:Cli.config ->
  file:string ->
  source:string ->
  segments:segment list ->
  span:Va_base.Span.t ->
  string ->
  string
(** Render a plain import-resolution error anchored on the quoted path string at
    [span]. Already-rendered multi-line errors pass through. *)

val apply_warning_policy :
  Cli.config option ->
  Va_base.Diagnostic.t list ->
  Va_base.Diagnostic.t list * bool
