(** Dead-code elimination before the LLVM optimizer.

    The whole import graph is merged into one module, so without pruning [opt],
    [llc], and the linker pay for every stdlib function in the graph whether the
    program calls it or not. [prune_mir] keeps only functions and globals
    reachable from the program roots; [prune_ir] then drops runtime definitions
    the emitted IR never references. Both are conservative: anything that might
    be reached indirectly is kept. *)

val prune_mir : Va_mir.Mir.module_ -> Va_mir.Mir.module_
(** Keep functions reachable from [main], global initializers ([init.*]), and
    exported [extern] definitions, following direct references, function values
    (vtable entries, thread spawn targets), and closures. Unresolved references
    keep every function whose name could match. Globals keep when referenced or
    initialized. Type declarations are kept whole. *)

val prune_ir : string -> string
(** Drop unreferenced [__va_*] / [va.*] function definitions and globals from
    emitted LLVM IR. Everything else is a root: [main], [_start], weak libc
    routines, exported symbols, [llvm.compiler.used] targets, declarations, and
    metadata. *)
