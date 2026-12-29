# Known issues

Tracked separately from feature work. Each entry states the symptom,
a reproduction, and what is known about the cause.

## llc crashes on a 64K stack array in main

Status: open, reproduced 2026-12-29.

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
