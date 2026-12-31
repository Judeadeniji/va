(** The lint family registry: one list every surface reads.

    A family is a named group of diagnostics that share one level. The manifest
    [[lint]] section, [-W] flags, [#[allow(...)]], the language server, and
    [va lint] all resolve names and codes through this module, so a new family
    is added in exactly one place. Slice A correctness lints join by adding a
    row here and emitting its code; the level, allow, fix, and JSON plumbing
    then applies without further wiring. *)

type level =
  | Allow
  | Warn
  | Deny
  | Forbid
      (** [Allow] silences the family. [Warn] reports a warning. [Deny] reports
          an error. [Forbid] reports an error and cannot be lowered by a local
          [#[allow(...)]]; only a command-line flag, which outranks the
          manifest, can lower it. *)

type family = {
  fname : string;
  fcode : string;
  fdefault : level;
  fdoc : string;
}

val families : family list
(** Every family, in code order. [naming] defaults to [Allow]: naming
    conventions are opt-in only. *)

val group_name : string
(** ["lint"]: the group name that sets every family at once in the manifest, in
    [-W] flags, and in [#[allow(lint)]]. *)

val find : string -> family option
val of_code : string -> family option

val is_known_name : string -> bool
(** A family name or the group name. *)

val level_of_string : string -> level option
val level_to_string : level -> string

val names : string list
(** Family names plus the group name, for suggestions and errors. *)
