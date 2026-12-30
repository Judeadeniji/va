(** Cross-call analysis cache for editor diagnostics: lowered modules,
    per-source facts, partial-analysis results, and editor type display, each
    bounded least-recently-used. [Driver_lsp_diag] fills these tables; this
    module owns their shape and bounds. *)

type entry = {
  literal : string;
  canonical : string;
  path : string;
  hir : Va_hir.Hir.module_;
}
(** One flattened dependency of a loaded module. *)

type loaded = {
  hir : Va_hir.Hir.module_;
  flat : entry list;
  mir_warnings : Va_base.Diagnostic.t list;
  unused : Va_base.Diagnostic.t list;
}
(** A lowered module with its flattened dependencies and the warnings computed
    alongside it. *)

type cache = {
  table : (string, loaded) Driver_lsp_cache.t;
  facts : Driver_lsp_facts.table;
  recovered :
    (string, Va_hir.Hir.module_ option * Va_base.Span.t list) Driver_lsp_cache.t;
  type_analyses : (string, Driver_lsp_binding_tys.analysis) Driver_lsp_cache.t;
}
(** Held by the server and passed in explicitly. Resolution itself is never
    cached, so files created, deleted, or repointed between calls are picked up.
*)

val create_cache : unit -> cache

val cached_type_analysis :
  cache -> string -> Driver_lsp_binding_tys.analysis option
(** Editor type display cached under a caller-computed fingerprint of everything
    the analysis read. *)

val store_type_analysis :
  cache -> string -> Driver_lsp_binding_tys.analysis -> unit

val invalidate_type_analyses : cache -> unit
(** Drop cached type display, for events a content fingerprint of the open
    buffers cannot see: files changing on disk, workspace folders moving. *)

val normalize_path : string -> string
(** Lexically normalize to an absolute path, for comparing dependency paths with
    document paths. *)

val canonical_of_path : string -> string
(** Canonical module identity for a path: the standard library identity when the
    path is in the standard library tree, else the real path. *)

val forget_document : cache -> uri:string -> unit
(** Release a closed document's own lowered modules, keeping dependency entries
    for the next document that imports them. *)
