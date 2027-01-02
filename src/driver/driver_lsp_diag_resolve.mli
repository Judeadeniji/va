(** Import resolution for editor diagnostics: the shared analysis context and
    turning an import literal into a path, a compiler-backed package, or one
    edge diagnostic. Split out of [Driver_lsp_diag], which owns reachability
    demand and lowering. *)

include module type of Driver_lsp_diag_cache

type broken = {
  hir : Va_hir.Hir.module_ option;
  diags : Va_base.Diagnostic.t list;
  wrap : bool;
  tainted : bool;
}
(** A dependency that could not load. [hir] is present when typechecking
    succeeded and a later stage failed. [wrap] means [diags] are in the
    dependency's coordinates and the consumer reports one edge diagnostic
    embedding the first of them. [tainted] means the outcome depended on the
    import stack (a cycle) and must not be memoized. *)

type outcome =
  | Loaded of loaded * string
  | Compiler_backed
  | Broken of broken
      (** One module's load result; the string is its subtree fingerprint. *)

type resolution =
  | Resolved of string * string
  | Backed
  | Failed of broken
      (** [Resolved (path, canonical)]: where an import literal points. *)

type context = {
  target : Va_base.Target.t;
  roots : string list;
  buffers : (string * string) list;
  cache : cache;
  root_package : string;
  memo : (string, Driver_reach.demand * outcome) Hashtbl.t;
  resolve_memo : (string * string, resolution) Hashtbl.t;
  read_memo : (string, (string, unit) result) Hashtbl.t;
  canonical_memo : (string, string) Hashtbl.t;
  identity_memo : (string, string) Hashtbl.t;
  dep_paths : string list ref;
  lint_levels : Driver_lint_config.t;
  include_tests : bool;
}
(** Per-analysis state. The memos live for one analysis only, so resolution
    itself is never cached across requests. [root_package] decides which modules
    are own-package (analyzed whole) and which are dependencies (analyzed only
    as reached). [include_tests] typechecks [test]/[bench] bodies in the root
    document only. *)

val first_error : Va_base.Diagnostic.t list -> Va_base.Diagnostic.t option

val read_source : context -> string -> (string, unit) result
(** Open buffers win over disk. *)

val package_identity_memoized : context -> string -> string

val resolve_literal : context -> from_file:string -> string -> resolution
(** Resolve one import literal exactly as [Driver.load_hir] does: [alias]
    shorthand, relative paths, manifest dependencies, then standard library
    sources. *)
