# Array length bound is total byte size, not element count

**Status:** Accepted (user-approved 2026-12-29)
**Date:** 2026-12-29
**Supersedes:** -
**Superseded by:** -

## Context

The typechecker rejected array lengths above 100,000,000 elements.
That cap was an implementation guard with no design basis, and it
was backwards as a size limit: `[100000001]u8` (about 100 MB) was
rejected while `[100000000]u64` (800 MB) was accepted. The user
asked why the fixed cap existed and approved replacing it with a
byte-size bound.

## Decision

1. **No element-count cap.** Array length is a compile-time
   constant, 0 or more. A negative length is a plain compile error.
2. **Maximum object size.** An array type is rejected when its
   total size, length times element stride (element size rounded
   up to its alignment), exceeds `isize` max bytes for the target
   pointer width: 9223372036854775807 bytes on 64-bit targets,
   2147483647 on 32-bit targets. A byte offset into any array
   therefore fits in a signed pointer-sized integer, and size
   arithmetic is checked with saturating operations so it cannot
   wrap.
3. **Nested arrays multiply** through the same bound, since the
   inner array size is the outer element stride.
4. **Named element types** use their visible struct fields for the
   size estimate. A named type whose size is not visible at the
   array type (for example an enum, or a type from a module whose
   fields are not loaded) counts as at least one byte per element,
   which still bounds the count by the maximum object size.
5. **Diagnostic wording** names the problem plainly: the element
   count, the bytes per element, and the maximum object size. No
   internal decision IDs in user-facing text.

## Consequences

- `[100000001]u8` and `[100000000]u64` are both valid types on
  64-bit targets. Whether such a value fits in memory or on a
  stack is a runtime and allocation question, not a type question.
- Absurd types such as `[2000000000000000000]u64` fail at type
  formation with a size error instead of wrapping layout math or
  producing an invalid LLVM array type.
- A length supplied by a comptime parameter is substituted during
  specialization; the bound is checked wherever the length is a
  known compile-time constant at type formation.
