# 0073: SIMD plan

**Status:** Accepted (user-ratified 2026-12-29); open parts superseded by [0092](0093-simd-v1.md), which records SIMD v1 as landed

## Decision

SIMD is in scope for VA, sequenced after the standard library is
stable. It is not part of the current core or stdlib work. Until it
lands, inline assembly is the only SIMD path.

The planned design:

- Fixed-size vector types spelled `vec(T, N)`, where `T` is a numeric
  scalar type and `N` is a compile-time lane count. They lower to
  LLVM vector types, for example `vec(f32, 4)` lowers to
  `<4 x float>`.
- Arithmetic and comparison operators apply elementwise to vectors of
  the same shape, with the same checked semantics as scalar code in
  safe mode: no undefined behavior, no `nsw`/`nuw`/`fast-math` flags
  in emitted LLVM IR.
- Lane operations (extract, insert, shuffle, horizontal reduce) are
  compiler intrinsics, added to the closed intrinsic list when the
  feature is implemented.
- Vector widths and operations are gated on target features, so a
  program that uses no vectors stays portable, and using a width the
  target cannot support is a compile-time diagnostic, not a silent
  fallback or an illegal instruction.
- Loads and stores of vectors follow the existing alignment rules,
  with unaligned access through the existing unaligned intrinsics.

This closes Q-SYS-6 in `docs/11-systems-access.md`: SIMD types and
intrinsics are in scope, after stdlib, rather than left permanently
to inline assembly.
