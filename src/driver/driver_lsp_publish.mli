(** Publishing diagnostics, including republishing importers when a dependency
    they rely on changes. *)

type t

val create : unit -> t

val cache : t -> Driver_lsp_diag.cache
(** The shared lowered-module cache, so type display reuses the analysis
    diagnostics already paid for. *)

val publish :
  t ->
  send:(Driver_lsp_json.json -> unit) ->
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  uri:string ->
  string ->
  unit
(** Publish diagnostics for one document, then republish every open document
    whose diagnostics depended on that file, so fixing a dependency clears the
    importer's squiggles without touching the importer. *)

val dependents :
  t ->
  send:(Driver_lsp_json.json -> unit) ->
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  changed_uri:string ->
  unit
(** Republish open documents that depended on [changed_uri], for use when that
    document closes and its buffer stops winning over disk. *)
