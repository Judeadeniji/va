(* Cancellable blocking helpers (cancellation A): composition of the
   backdrop node, fd io, sleep/wait, and fmt result runtime pieces. *)

open Va_base
open Llvm_emit_runtime_cancel_sys

let emit (t : Target.t) =
  let bits = t.ptr_bits in
  fix_same_width_casts
    (Llvm_emit_runtime_cancel_owned.owned_ir
    ^
    if t.freestanding || t.os = Target.Freestanding then
      Llvm_emit_runtime_cancel_fmt.freestanding_ir
      ^ Llvm_emit_runtime_cancel_fmt.fmt_ir bits
    else
      match numbers t with
      | Some n ->
          Llvm_emit_runtime_cancel_node.linux_ir n
          ^ Llvm_emit_runtime_cancel_io.linux_io_ir n
          ^ Llvm_emit_runtime_cancel_io.linux_stdout_ir bits
          ^ Llvm_emit_runtime_cancel_io.linux_wait_ir n
          ^ Llvm_emit_runtime_cancel_fmt.fmt_ir bits
      | None ->
          Llvm_emit_runtime_cancel_fmt.fallback_ir
          ^ Llvm_emit_runtime_cancel_fmt.fmt_ir bits)
