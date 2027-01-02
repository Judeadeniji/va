(** #[must_consume(using = [...])] declaration validation: parse-level shape,
    finisher existence and signature checks, and declaration metadata. The
    metadata is the sole non-allocator must-consume recognition source for flow
    checking. *)

val join_handle_decl : Hir.must_consume_decl
(** The compiler-generated thread.JoinHandle(T) declaration. Its finishers are
    join and detach; there is no close method. *)

val backdrop_surface_decls : Hir.must_consume_decl list
(** Synthetic declarations for the compiler-backed backdrop surface, used when
    the backdrop package is not loaded. *)

val validate :
  Typeck_state.ctx -> Va_syntax.Ast.item list -> Hir.must_consume_decl list
(** Validate every #[must_consume] declaration in the module and return its
    metadata, including for declarations that failed validation, so the type
    keeps its must-consume classification and dependent flow errors stay
    suppressed behind the declaration error. *)

val is_annotated_named : Typeck_state.ctx -> string list -> bool
(** Whether a named type path is an annotated must-consume type, resolving bare
    local names and stdlib package spellings. *)
