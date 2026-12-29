(** Shared helpers for editor diagnostics: diagnostic deduplication and merging
    imported type declarations into a consumer module, mirroring
    [Driver.load_hir]. *)

val dedupe_diags : Va_base.Diagnostic.t list -> Va_base.Diagnostic.t list
(** Drop exact duplicates and sort by span, code, and message. *)

val dedupe_entries : ('a -> 'b) -> 'a list -> 'a list
(** Keep the first entry per key. *)

val merge_dep_decls :
  (string * Va_hir.Hir.module_) list -> Va_hir.Hir.module_ -> Va_hir.Hir.module_
(** Prepend qualified struct/enum/alias declarations from direct dependencies,
    given as (canonical identity, module) pairs, so MIR lowering sees their
    layouts. *)
