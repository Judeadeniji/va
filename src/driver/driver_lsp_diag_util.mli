(** Shared helpers for editor diagnostics: diagnostic deduplication and merging
    imported type declarations into a consumer module, mirroring
    [Driver.load_hir]. *)

val dedupe_diags : Va_base.Diagnostic.t list -> Va_base.Diagnostic.t list
(** Drop exact duplicates and sort by span, code, and message. *)

val tags_of_code : string -> int list
(** LSP diagnostic tags for a code: [1] (Unnecessary, greyed out) for findings
    whose span is dead weight, [2] (Deprecated, struck through) for deprecated
    and legacy forms, [] otherwise. New lint codes that flag removable or
    deprecated code belong here so every publish path greys them the same way.
*)

val dedupe_entries : ('a -> 'b) -> 'a list -> 'a list
(** Keep the first entry per key. *)

val merge_dep_decls :
  (string * Va_hir.Hir.module_) list -> Va_hir.Hir.module_ -> Va_hir.Hir.module_
(** Prepend qualified struct/enum/alias declarations from direct dependencies,
    given as (canonical identity, module) pairs, so MIR lowering sees their
    layouts. *)

val lint_levels_for :
  normalize_path:(string -> string) ->
  buffers:(string * string) list ->
  string ->
  Driver_lint_config.t
(** Lint levels for a file from its nearest [va.toml]; an unsaved manifest
    buffer in [buffers] (normalized path to text) wins over disk. *)

val root_cache_suffix :
  include_tests:bool -> lint_levels:Driver_lint_config.t -> string

val dedupe_and_level :
  Driver_lint_config.t -> Va_base.Diagnostic.t list -> Va_base.Diagnostic.t list
