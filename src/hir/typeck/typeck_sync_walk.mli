val walk_block : Typeck_sync_types.env -> Hir.block -> unit
(** Classify one method body: raises [Typeck_sync_types.Unclassifiable] with the
    reason when shared state is touched outside a synchronized operation. *)
