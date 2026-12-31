(** Effective lint levels for one package, and where they come from.

    Precedence, lowest first: family defaults (naming is off), then the package
    manifest [[lint]] section in the order written (a [lint = "..."] group entry
    sets every family at that point, so a later specific entry wins over an
    earlier group and the other way round), then [-W] command-line flags in the
    order given. A local [#[allow(...)]] sits above all of these except
    [forbid], which it cannot lower. *)

type t

val default : t

val of_manifest : (string * Va_base.Lint_family.level) list -> t
(** Manifest [[lint]] entries in written order. *)

val apply_cli : t -> string list -> t
(** Apply [-W] flag values in order: [error] is handled by the caller (it
    promotes warnings, it is not a level), a bare family name means [warn], and
    [no-], [allow-], [warn-], [deny-], and [forbid-] prefixes set that level.
    Unknown values are ignored here; the CLI parser rejects them before this
    point. *)

val cli_only : string list -> t
(** Defaults plus CLI flags, for modules outside the root package: a
    dependency's warnings answer to its own manifest, not the root package's,
    but explicit flags apply everywhere. *)

val level_of : t -> string -> Va_base.Lint_family.level

val fingerprint : t -> string
(** Stable text form, for cache keys. *)

val for_file : string -> (t, string) result
(** Levels from the nearest [va.toml] at or above the file, without CLI flags.
    [Ok default] when there is no manifest. [Error msg] when the manifest exists
    but does not parse. *)

val for_file_with_cli : string -> string list -> (t, string) result

val of_manifest_text : string -> (t, string) result
(** Levels from manifest text, for an unsaved editor buffer. *)
