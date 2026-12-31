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

val warning_name_of_code : string -> string option

val apply_lint_levels :
  Driver_lint_config.t -> Va_base.Diagnostic.t list -> Va_base.Diagnostic.t list
(** Drop [allow] families, set severity from [warn]/[deny]/[forbid]. Diagnostics
    that are already errors under an [E] code pass through unchanged. *)

val apply_warning_policy :
  ?levels:Driver_lint_config.t ->
  Cli.config option ->
  Va_base.Diagnostic.t list ->
  Va_base.Diagnostic.t list * bool
(** [apply_lint_levels] plus [-Werror] promotion. Without [levels], defaults
    plus the config's [-W] flags are used. *)
