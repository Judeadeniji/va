(** Syscall numbers and IR text helpers for the cancellable runtime. *)

type numbers = {
  read : int;
  write : int;
  close : int;
  fstat : int;
  ppoll : int;
  eventfd2 : int;
  pidfd_open : int;
  wait4 : int;
  mode_off : int;
}

val numbers : Va_base.Target.t -> numbers option
val fix_same_width_casts : string -> string
