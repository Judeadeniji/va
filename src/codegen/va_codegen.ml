open Va_mir
module Llvm_emit = Llvm_emit
module Verify_ub_free = Verify_ub_free

let emit_module = Llvm_emit.emit_module
let check_llvm_ir = Verify_ub_free.check
let check_optimized_llvm_ir = Verify_ub_free.check_optimized
