open Va_base

(** Pure target-based source file discovery/filtering.

    A [.va] file with no recognized target suffix is generic and accepted by
    every target. Otherwise the most specific recognized suffix
    ([_<os>_<arch>.va], [_unix_<arch>.va], [_<os>.va], [_unix.va], or
    [_<arch>.va]) must match the active target; a recognized suffix for another
    target is rejected. [_unix] matches Linux, macOS, and FreeBSD only. *)

val suffixes_for : Target.t -> string list
val accepts : Target.t -> string -> bool

(** [filter target paths] keeps matching paths in input order. *)
val filter : Target.t -> string list -> string list
