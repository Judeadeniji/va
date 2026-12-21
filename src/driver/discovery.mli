open Va_base
(** Target-based source file filtering by suffix
    ([_<os>.va], [_<arch>.va], [_<os>_<arch>.va], [_unix.va], [_unix_<arch>.va]).

    Skeleton placeholder. Pure. *)

val suffixes_for : Target.t -> string list
val accepts : Target.t -> string -> bool
