# 0090: Internal calling convention

Status: accepted and implemented 2026-12-29 (user queued the Odin
ABI steps; copy means copy).

## Decision

- A parameter holds the call-time value at every size. Arguments
  are snapshotted when evaluated, left to right; a later argument,
  a global write, or another pointer argument cannot change an
  earlier large parameter.
- Aggregates over 16 bytes travel internally as `ptr noalias
  readonly` to a caller-owned copy, never a pointer into the
  caller's variable. The same local passed twice gets two copies.
  Large results travel through a caller slot, `ptr noalias
  sret(T)`, written directly by the callee.
- Conservative first landing: the caller always copies. Copy
  elision for temporaries, non-escaping locals, read-only data,
  and callees that provably write nothing outside their frame is
  future work and is not claimed. Scalarizing aggregates of 16
  bytes or less and splitting two-word types into separate
  register parameters are also future work; today they travel as
  first-class LLVM aggregates, which the optimizer usually keeps
  in registers.
- The C boundary is unchanged: platform classification, `byval`,
  and `sret` as before. Exported VA functions keep the C ABI.
- VA has no implicit context, so there is no context register.
  Backdrop and allocator parameters are ordinary explicit
  parameters.

The zero-UB promise is not fully met yet; nothing here changes
that status.
