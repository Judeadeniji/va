val format_diagnostics :
  ?config:Cli.config ->
  ?file:string ->
  ?source:string ->
  Va_base.Diagnostic.t list ->
  string

val apply_warning_policy :
  Cli.config option ->
  Va_base.Diagnostic.t list ->
  Va_base.Diagnostic.t list * bool
