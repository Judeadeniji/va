(** Editor diagnostics with compiler parity.

    Diagnostics are produced by loading the document's import graph the same way
    [va check] does: relative imports, manifest dependencies, and real standard
    library sources, with transitive imports flattened into each consumer and
    canonical module identity preserved. Reachability matches [va check] too:
    every own-package declaration is analyzed, while a dependency (the standard
    library included) is analyzed only as reached from the document, so an
    unreached broken declaration in a dependency reports when that file is
    opened or under [va check --check-deps], not on every importer. A member the
    compiler can resolve therefore resolves in the editor, at any depth, and a
    broken reached dependency reports one diagnostic on the import instead of a
    cascade of missing-member errors in the importer.

    Deliberate divergences from [va check]: open buffers win over disk,
    dependency warnings are published on the dependency itself rather than on
    importers, warning policy flags are not mirrored, manifest/lockfile
    validation is left to [va check], and the open document's [test]/[bench]
    bodies are checked (as [va test] would) even though [va check] prunes them.
*)

type cache = Driver_lsp_diag_cache.cache
(** Cross-call cache of lowered modules, keyed by canonical identity and a
    fingerprint of the module's source and import subtree. Held by the server
    and passed in explicitly; resolution itself is never cached, so files
    created, deleted, or repointed between calls are picked up. *)

val create_cache : unit -> cache

val normalize_path : string -> string
(** Lexically normalize to an absolute path, for comparing dependency paths with
    document paths. *)

val diagnostics_of :
  cache:cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Va_base.Diagnostic.t list * string list
(** Diagnostics for one document, plus the normalized paths of every file its
    analysis depended on, so the server can republish this document when one of
    those files changes. *)

val analysis_of :
  ?recover:bool ->
  ?include_tests:bool ->
  cache:cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Va_base.Diagnostic.t list
  * string list
  * Va_hir.Hir.module_ option
  * Va_base.Span.t list
(** Like [diagnostics_of], plus the lowered HIR module when typechecking
    succeeded, so inferred types come from the same analysis that produced the
    diagnostics. When the module does not typecheck, a recovered HIR from
    partial analysis is returned instead (see [Driver_lsp_recover]), together
    with the neutralized regions whose types must be suppressed; the region list
    is empty for a clean analysis. Diagnostics are always from the original
    analysis, unchanged. [~recover:false] skips partial analysis for
    workspace-wide requests that would otherwise pay recovery rounds for every
    broken file they touch. *)

val cached_type_analysis :
  cache -> string -> Driver_lsp_binding_tys.analysis option
(** Editor type display cached under a caller-computed fingerprint of everything
    the analysis read. *)

val store_type_analysis :
  cache -> string -> Driver_lsp_binding_tys.analysis -> unit

val invalidate_type_analyses : cache -> unit
(** Drop cached type display. The server calls this when files change on disk or
    workspace folders move, the two events a content fingerprint of the open
    buffers cannot see. *)

val forget_document : cache -> uri:string -> unit
(** Release a closed document's own lowered modules, keeping dependency entries
    for the next document that imports them. *)
