# 0094: The VA internal calling convention is a documented, versioned ABI

Status: accepted 2026-12-30 (user ruling: the calling convention
should be stable, not unstable; documented and versioned before 1.0,
not frozen today). This record supersedes the part of
[0021](0021-D-ECO-6-compatibility-matrix.md) that called pure-VA
calling conventions intentionally unstable. The rest of 0021 stands.

## Decision

The VA internal calling convention, as specified by
[0090](0090-internal-calling-convention.md) and the vector transport
rule in [0093](0093-simd-v1.md), is a documented, versioned ABI. The
convention in effect on 2026-12-30 is **internal ABI version 1**.

- **Stable within an ABI version.** Compilation units built for the
  same internal ABI version and the same target interoperate at the
  VA-to-VA call boundary. The convention does not change silently,
  and it does not change as a side effect of unrelated work.
- **Change before 1.0 requires an explicit ABI version bump.** A
  change to the convention lands only with a decision record that
  increments the internal ABI version and states what changed and
  what breaks. Optimizations that are not observable at the call
  boundary do not need a bump; anything a caller, callee, thunk,
  trampoline, or assembly file could observe does. Queued work in
  this class, including panic-propagation changes and any copy
  elision or scalarization that changes observable transport, must
  go through the bump rather than land as silent drift.
- **Frozen at 1.0.** At 1.0 the then-current internal ABI version
  freezes under the compatibility policy in 0021, whose rows are
  stable after 1.0. Changing it after that requires that policy's
  breaking-change path.

An internal ABI version identifies the documented VA-to-VA call
boundary for a target: how parameters and results travel, the
snapshot and copy-ownership guarantees a callee may rely on, the
large-aggregate and large-result transport, the slice and `str`
two-word transport, the vector transport exemption, how panics
propagate across VA frames, and the same rules as they apply to
indirect calls, thunks, and thread trampolines. It is distinct from
the target ABI selected in a triple (`gnu`, `musl`, `msvc`, `none`),
which names the C library opt-in and is reported by `builtin.abi`.

## Boundaries this ruling does not move

- **C and OS FFI ABI.** `extern "c"` functions and `#[c]` layout
  types keep the platform C calling convention and data layout,
  stable per target platform description, exactly as 0021 already
  had it. Exported VA functions keep the C ABI.
- **Default struct and union layout.** Not covered by this ruling.
  Default layouts, including niche packing for `T | null`, remain
  as 0021 had them: not stable across compiler releases. Only
  `#[c]` layout is a platform promise.
- **Standard library ABI.** Not covered by this ruling. The std ABI
  remains not stable, as 0021 and the compatibility table in
  [18](../18-specification-and-ecosystem.md) already had it. The
  standard library is compiled from source with the toolchain.
- **Standard library API.** Unchanged. It ships with the toolchain
  and follows the 1.x additive and edition-gated policy.
- **Error tag values.** Internal error tags stay opaque and are not
  part of the internal ABI version. Their numeric values may differ
  across separate builds, and FFI or wire protocols must use
  explicit integer-backed error enums, per
  [0040](0040-D-ERR-12-error-tag-numeric-values.md).

Because default layout, std ABI, and symbol naming are outside the
internal ABI version, matching ABI versions are necessary for
VA-to-VA call compatibility but are not by themselves a promise
that prebuilt binary VA libraries can be mixed across compiler
releases. VA does not distribute or promise that today.

## Mechanism status

No compiler mechanism exposes the internal ABI version yet. There
is no `va env` field for it, no `builtin` constant for it, and no
object-file marker a linker or tool can check. Version 1 is
currently a documented policy identity, not an enforced one.
Follow-up work, before any feature depends on checking it: expose
the version to users and tools (for example in `va env`), stamp it
into emitted objects, and reject or plainly diagnose a link that
mixes internal ABI versions. Until that lands, no doc may claim
the compiler enforces ABI-version matching.

## Assembly implication

File-level assembly is not implemented yet. When it lands, assembly
written against the VA internal calling convention is tied to an
internal ABI version and must be revisited when that version bumps,
while assembly written against `extern "c"` follows the platform C
ABI. This record does not design the assembly feature.

The zero-UB promise is not fully met yet; nothing here changes that
status.
