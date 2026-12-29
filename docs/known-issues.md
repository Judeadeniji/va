# Known issues

Tracked separately from feature work. Each entry states the symptom,
a reproduction, and what is known about the cause.

## llc crashes on a 64K stack array in main

Status: open, reproduced 2026-12-29. A 256 KiB frame array crashes
the same way (verified 2026-12-29, UB ledger O13); stack probes are
present and deep recursion with 8 KiB frames panics cleanly on main
and spawned threads, so this is compiler robustness, not runtime
corruption. Close by fixing or bounding the llc crash with a plain
frame-size diagnostic.

```va
fn main(): i32 {
    var buf: [65536]u8
    buf[65535] = 42
    return i32(buf[65535])
}
```

`va build` on this program makes LLVM's `llc` terminate by signal
(SelectionDAG, probe-stack interaction) instead of producing a
binary. Smaller stack arrays work; the mem-routine tests use 8192
bytes. The failure is in machine-code generation for the large
stack frame, not in type checking: `va check` accepts the program.
Until fixed, keep single stack arrays well under 64K or allocate
through an explicit allocator.

## LSP does not expand file-suffix module groups

Status: open, recorded 2026-12-29.

`va check` loads a module as its generic file plus the target
variants selected by file name suffix (`platform.va` with
`platform_linux.va`, chapter 13 of the book). The LSP diagnostic
loader (`src/driver/driver_lsp_diag.ml`) mirrors `va check` for
ordinary imports but does not expand these groups, so in the editor
a suffix-split module can show false errors (a helper defined only
in `platform_linux.va` looks missing) or miss errors that only the
variant file contains. `va check` is the authority until the LSP
loader expands groups the same way, including mapping diagnostics
back to the variant file they came from.

## driver.ml is over the 600-line cap

Status: open, recorded 2026-12-29.

`src/driver/driver.ml` is 919 lines, over the 600-line cap in
AGENTS.md section 3.3, and is the largest of the files the
organization checker reports over the cap (19 violations when run
directly on 2026-12-29, including several typechecker and codegen
files). New driver logic should go in focused sibling modules
(`driver_group.ml`, `driver_diag.ml`, and friends) rather than
growing `driver.ml` further. Splitting it by responsibility
(module loading, check matrix, build/run, dump) is tracked here
instead of being folded into feature slices.

## Array element struct-field assignment writes the wrong place

Status: open, recorded 2026-12-29 (found during mem stage 2).

`xs[0].a = 42` where `xs` is an array of structs does not update
`xs[0].a`; the program below exits 1 instead of 42, with spurious
unreachable warnings. Whole-element assignment
(`xs[0] = Rec { a: 42, b: 0 }`) works, and field assignment through
a slice element (`self.records[index].state = 1`) worked in the
heap debug allocator tests, so the bug is specific to at least the
array place path. Until fixed, assign whole elements or go through
a slice.

```va
struct Rec { a: usize, b: usize }
fn main(): i32 {
    var xs: [2]Rec
    xs[0].a = 42
    if xs[0].a != 42 { return 1 }
    return 42
}
```

## Cancellation wake is Linux-only and verified only there

Status: open, recorded 2026-12-29.

Backdrop cancellation and deadlines wake blocked pipe, socket, and
terminal reads and writes, `thread.sleep`, and `process.wait` on
Linux, without changing inherited descriptor flags. On macOS the
kqueue terminal path is not implemented and is unverified; Windows
and WASI wake behaviour is likewise unverified, and a blocked call
there may not wake until it completes on its own. Freestanding
targets support backdrop checks and in-memory adapters only. A
regular-file chunk already in flight, an fsync, and a hung network
filesystem block in the kernel cannot be cancelled anywhere. Join
cancellation and safe cross-thread explicit cancel wait on the
backdrop ownership split design; neither is implemented. The no-UB
promise for safe code is not met: safe VA code can still double-free
and use freed memory through the aliasing the compiler does not yet
rule out.
