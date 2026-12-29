(** Cancellable fd read/write/flush, stdout buffer, sleep, and wait. *)

val linux_io_ir : Llvm_emit_runtime_cancel_sys.numbers -> string
val linux_stdout_ir : int -> string
val linux_wait_ir : Llvm_emit_runtime_cancel_sys.numbers -> string
