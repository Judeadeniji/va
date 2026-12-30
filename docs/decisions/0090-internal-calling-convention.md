# 0090: Internal calling convention

Status: accepted and implemented 2026-12-29 (user queued the Odin
ABI steps; copy means copy).

## Decision

- A parameter holds the call-time value at every size. Arguments
  are snapshotted when evaluated, left to right; a later argument,
  a global write, or another pointer argument cannot change an
  earlier large parameter.
- Aggregates over 16 bytes travel internally as `ptr noalias
  readonly` to caller-owned memory. Large results travel through
  a caller slot, `ptr noalias sret(T)`, written directly by the
  callee.
- Copy elision (landed 2026-12-30): in release builds, a large
  argument loaded from a local or parameter slot whose address is
  never taken, or produced into a caller result slot as a
  temporary, is passed by pointing at that existing private memory
  instead of copying it again. The proof is that the address never
  leaked, so no other argument, global, closure, or thread can
  alias or write it during the call, and argument evaluation
  cannot write it either. The same source passed twice elides at
  most once, so two `noalias` parameters never denote the same
  memory; later occurrences copy. Anything else (globals, loads
  through pointers, address-taken locals, debug and sanitizer
  builds) keeps the caller copy. Read-only statics and
  no-write-callee elision remain future work and are not claimed.
- Two-word split (landed 2026-12-30): slice and `str` parameters
  travel internally as separate pointer and length pieces across
  definitions, direct and indirect calls, thunks, and thread
  trampolines. Memory layout is unchanged, results already return
  as the two-register struct, and the pieces never leak into an
  extern signature. Scalarizing other aggregates of 16 bytes or
  less remains future work.
- The C boundary is unchanged: platform classification, `byval`,
  and `sret` as before. Exported VA functions keep the C ABI.
- VA has no implicit context, so there is no context register.
  Backdrop and allocator parameters are ordinary explicit
  parameters.

## Stability

This convention is internal ABI version 1 under
[0094](0094-versioned-internal-abi.md): documented and versioned,
stable within the version, and changeable before 1.0 only with an
explicit ABI version bump recorded in a decision. It does not
change silently or as a side effect of unrelated work. No compiler
mechanism exposes or checks the version yet; 0094 records that as
follow-up work.

The zero-UB promise is not fully met yet; nothing here changes
that status.
