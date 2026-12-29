val validate : Typeck_state.ctx -> Hir.item list -> unit
(** Validate every #[synchronized] struct declared in this module: all fields
    private, no public or package method returning a pointer, slice, or other
    reference into internal state, and every such method classified as
    internally synchronized or touching no shared state. A method the classifier
    cannot prove fails the declaration, naming the method; membership is never
    inferred or grandfathered. *)
