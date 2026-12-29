# 0072 — Dump, not emit

**Status:** Accepted (user-ratified 2026-12-29)

## Decision

`va dump` is the one mechanism for compiler output other than the
executable:

- `va dump [ENTRY]` prints MIR; `--mir` spells that explicitly.
- `va dump --llvm [ENTRY]` prints LLVM IR (`--llvm-ir` is an alias).
- `va dump --asm [ENTRY]` prints assembly.
- `-o FILE` on any dump form writes to a file instead of stdout.
- Choose only one of `--mir`, `--llvm`, `--asm`.

The `--emit-bin`, `--emit-asm`, `--emit-llvm-ir`, and `--emit-docs`
build/run flags and their `--no-emit-*` twins are removed. Using one is
a usage error (exit 2) naming the replacement: `va dump --llvm`,
`va dump --asm`, `va doc`, or plain `va build`. The old `--ir` spelling
is likewise removed in favor of `--mir`, with the same style of error.

Dump headings go to stderr and only when color is enabled, so piped
stdout is plain MIR, LLVM IR, or assembly.
