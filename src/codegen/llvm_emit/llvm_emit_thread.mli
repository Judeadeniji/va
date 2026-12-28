open Va_base

val is_linux_x86_64 : Target.t -> bool

val emit : Target.t -> string
(** Thread/errno runtime IR: clone/futex helpers, state lock, thread finish
    protocol, errno capture storage (D-CON-1, D-SYS-3). *)
