(** LLVM atomic helpers behind the [sync] package. *)

val emit : unit -> string
(** Definitions for [__va_atomic_load], [__va_atomic_store], [__va_atomic_swap],
    [__va_atomic_fetch], [__va_atomic_compare_exchange], and
    [__va_atomic_fence]. Emitted on every target, including freestanding:
    atomics need no OS. *)
