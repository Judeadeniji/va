type module_group = {
  primary : string;
  files : string list;
  group_warnings : string list;
}

val resolve_module_group :
  target:Va_base.Target.t ->
  ?alias_sanctioned:bool ->
  from_file:string ->
  string ->
  (module_group option, string) result
(** Resolve a relative import to its selected module files for [target]: generic
    plus target-suffix variants of the stem, or every selected file of a
    directory module. [Error] when files exist but none is selected for this
    target. *)

val group_for_path :
  target:Va_base.Target.t -> string -> (module_group option, string) result
(** The module group around an already resolved file (entry point, dependency
    root, stdlib package). *)

val expand_module_group :
  ?config:Cli.config ->
  ?source_cache:(string, string) Hashtbl.t ->
  ?warning_sink:(string * int * int) list ref ->
  read_source:(string -> (string, string) result) ->
  target:Va_base.Target.t ->
  file:string ->
  group:module_group ->
  string ->
  (string * Driver_diag.segment list, string) result
(** Read and parse each selected file on its own (syntax errors name their file,
    duplicates across selected files name both), then return the files as one
    concatenated module source with the segment map that sends diagnostic spans
    back to the file each came from. *)
