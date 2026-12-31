# 0098: Float hardware intrinsics with feature-fact availability

Status: accepted 2026-12-31 (user ruling). Implemented in the
compiler slice that follows this decision; the book appendix is the
user-facing specification.

## Decision

The closed intrinsic set gains seven scalar float operations:
`@sqrt`, `@fabs`, `@ceil`, `@floor`, `@trunc`, `@rint` (one
argument) and `@fma` (three arguments). Arguments and result share
one type, `f32` or `f64`. They are safe operations: no `unsafe`
block, no panic, no errno, no floating-point flags read or promised.

Semantics are defined by the operation, not by the instruction a
target happens to select:

- `@sqrt` and `@fma` are correctly rounded (round to nearest, ties
  to even) under VA's floating-point contract, which assumes the
  default rounding mode and gradual underflow. `@fma(a, b, c)` is
  the exact value of `a * b + c` rounded once; it is the only
  fused multiply-add in the language. A separate `a * b + c` is
  never contracted, and no fast-math flag is emitted anywhere.
- `@ceil`, `@floor`, and `@trunc` round to an integral value in
  the named direction. `@rint` rounds to nearest, ties to even,
  always: it is not C `rint` and does not read a dynamic rounding
  mode, because VA has none.
- `@fabs` clears the sign bit and changes nothing else. A NaN
  keeps its payload exactly, including a signaling NaN, which is
  not quieted.
- For the other six, a NaN result's payload and sign are
  unspecified. No post-check canonicalizes them; that is the
  documented divergence from the generic `math` implementations,
  which construct their NaN results explicitly.
- Signed zeros, infinities, and subnormals follow IEEE 754 for
  each operation, as tabulated in the book appendix.
- Compile-time evaluation agrees bit for bit with runtime
  evaluation for operands that are values of the type, and does
  not leak host behavior: the evaluator computes these operations
  exactly, it does not call a host libm.

## Availability is a feature fact, not a libcall

An intrinsic lowers to its LLVM intrinsic (`llvm.sqrt`,
`llvm.fma`, `llvm.fabs`, `llvm.ceil`, `llvm.floor`, `llvm.trunc`,
`llvm.roundeven`) only where the declared target guarantees an
instruction for it. Where it does not, using the intrinsic is a
compile error naming the fix. The compiler never lowers one of
these to a libm call: VA does not link libm (D-CMP-3), and a
silent libcall would break that and hide a portability cliff.

Availability follows the declared target and declared CPU level
only. There is no runtime CPU detection. The default x86_64 build
is the portable baseline (SSE2): `@sqrt` and `@fabs` are
available, `@ceil`/`@floor`/`@trunc`/`@rint` need
`--cpu x86-64-v2` or higher (SSE4.1 rounding), and `@fma` needs
`--cpu x86-64-v3` or higher. A binary built for a higher level
requires that CPU; that is the existing `--cpu` contract, stated
here because `@fma` is its sharpest edge. On aarch64 all seven
are baseline. On wasm32 all but `@fma` are baseline instructions
(`f64.sqrt`, `f64.abs`, `f64.ceil`, `f64.floor`, `f64.trunc`,
`f64.nearest`, and the `f32` forms); base wasm has no scalar
fused multiply-add. On arm only `@sqrt` and `@fabs` are
guaranteed. On 32-bit x86 and riscv64 only `@fabs` is: x86 sqrt
would be x87 excess precision, and VA's riscv64 baseline does not
enable the F/D extensions, so the other operations would be
libcalls.

Two boolean target facts expose the feature side, separate from
the architecture fact: `builtin.cpu_has_fma` and
`builtin.cpu_has_fp_round`. They are target facts in the usual
sense: a branch on one is pruned before typechecking, so portable
code writes the intrinsic behind the fact and a fallback in the
other branch, and each target checks only the branch it takes.
Only CPU levels VA knows set these facts, plus the architecture
baselines above. `--cpu native` and specific model names do not:
the exact host feature set is not a target fact, matching how
`builtin.simd_bits` already behaves. Code that wants `@fma` on
x86_64 asks for `--cpu x86-64-v3` by name.

## Limits, stated plainly

- Scalar only. Vector lanes do not take these intrinsics yet.
- `@sqrt` and `@fma` hardware instructions respect the ambient
  hardware rounding mode. VA offers no safe way to change it and
  the contract assumes the default; foreign code that changes it
  through FFI is outside the contract, as are FTZ/DAZ modes. VA
  itself never sets any of these.
- The `math` package does not select these intrinsics yet. That
  selection, per architecture, is the following work; until then
  `math.sqrt` and friends are the generic implementations on
  every target, with their existing accuracy contract.
