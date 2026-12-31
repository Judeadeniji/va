(** [#[allow(... )]] bookkeeping shared by every lint producer.

    One tracker per file. Producers push an item's allow records while walking
    it and report each diagnostic they would emit through {!suppresses}: it
    marks the record used and answers whether the diagnostic is silenced. A
    [forbid] family is never silenced, and {!finalize} turns that into an error
    on the allow itself, an unknown family name into an error, and a record that
    suppressed nothing into an [unused_allow] warning with a fix that removes
    it. *)

type t
type record

val create : Driver_lint_config.t -> Va_syntax.Ast.file -> t
(** Pre-scan every item in the file, nested items included, so all producers
    share one record per allow argument. *)

val records_of_item : t -> Va_syntax.Ast.item -> record list
val name_of : record -> string

val suppresses : t -> record list -> string -> bool
(** [suppresses t active family]: an active record names [family] or the [lint]
    group, the family level is not [forbid], and the family is not already
    silenced by configuration. Marks the matching records used. When
    configuration already allows the family the record does no work, so it stays
    unused and {!finalize} reports it. *)

val suppresses_at : t -> Va_base.Span.t -> string -> bool
(** [suppresses] for a diagnostic from another pass: active records are the
    allows on items whose span contains the diagnostic span. *)

val mark_used : t -> record list -> string -> unit
(** Mark active records for [family] used without suppressing anything, for
    producers that cannot see the diagnostic they silenced (a deprecated use the
    typechecker swallowed). *)

val finalize : t -> Va_base.Diagnostic.t list
(** Unknown-name errors, forbid-allow errors, and unused-allow warnings, in
    source order. *)
