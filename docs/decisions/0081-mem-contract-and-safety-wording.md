# Mem contract, safety wording, and allocation handles

**Status:** Accepted (user-approved 2026-12-29, mem stage 1)
**Date:** 2026-12-29
**Supersedes:** the unconditional zero-UB wording of D-SAF-12 (decision 0032)
**Superseded by:** -

## Context

The mem design contradicted itself. D-SAF-12 promised unconditional zero
undefined behavior in safe code, while D-MEM-1 and D-SAF-3 admitted that
dangling heap allocations, use-after-free, and double-free are not prevented.
Both cannot be true for a manual allocator model with no borrow checker.
Stage 1 of the mem package also needed a concrete allocator contract:
whether resize can move, who zeroes grown memory, what empty allocations
are, and which operations safe code may call.

## Decision

1. **Exact safety guarantee.** Compiler-checked operations (bounds, slicing, checked arithmetic, division, copy lengths, frame escape) panic instead of invoking undefined behavior. Manual allocator ownership is a contract, not a proof: double free, use after free, freeing or resizing with a mismatched allocator, length, or alignment, using a slice after a successful resize or remap, reading uninitialized memory obtained through `unsafe`, and forged views can corrupt memory or crash, because the compiler does not track heap ownership. A debug allocator (planned) detects some of these mistakes during development; it does not prevent them or prove a program correct.
2. **Allocator vtable.** `mem.Allocator` is a context pointer plus four
   slots: `alloc`, `resize` (in place, returns bool), `remap` (may move,
   returns `?[*]u8`, null leaves the original valid), and `free`. Calling a
   vtable field directly requires `unsafe`, because the raw vtable hands
   out uninitialized memory. There are no default allocator parameters.
3. **Helper-boundary initialization.** Safe `mem` helpers initialize what
   they return: `alloc_bytes` and typed allocation zero or fill, grown
   space from resize, remap, and grow is zeroed or filled. Uninitialized
   forms (`alloc_bytes_uninit`, `alloc_slice_uninit`, `create_uninit`) and
   the raw byte helpers (`resize_bytes`, `remap_bytes`, `free_bytes`)
   require `unsafe`. So do view constructors that forge a view from raw
   parts (`slice_from_ptr`, `str_from_bytes_unchecked`, and the unchecked
   byte reinterpretations).
4. **Zero-valid and any-bit-pattern-valid types.** Zeroing is only sound
   for types whose all-zero bytes are a valid value. The compiler enforces
   this at `mem` call sites and generic instantiations, and
   `@is_zero_valid(T)` exposes the same judgment as a compile-time bool.
   Safe `bytes_as_slice` requires every bit pattern of the element type to
   be valid (`@is_any_bits_valid(T)`); safe `slice_as_bytes` additionally
   requires no padding, so padding bytes are never exposed. Unchecked
   variants exist behind `unsafe`.
5. **Resize and remap return the slice.** `resize_slice` and its init
   variant return `?[]T`, like remap. After a successful resize, remap, or
   grow, the old slice value must not be used again. After a failed one
   (null or error), the original slice is still valid.
6. **Empty and overflow.** Empty allocations are dangling, never null, and
   are never passed to the vtable free or remap slots. Size computations
   are checked; overflow is `AllocError.OutOfMemory`, never a wrap.
   Alignment must be a power of two; allocation reports
   `AllocError.InvalidAlignment`, resize and remap report failure.
7. **Copy.** `mem.copy` requires equal lengths, checked like bounds in
   every optimize mode including release-fast: unequal lengths panic with
   exit code 101. It is overlap-safe and returns `void`.
8. **Read-only slices.** `[]const T` is a spellable type: a slice view
   that cannot be written through. A mutable `[]T` converts to it
   implicitly. `mem.bytes_from_str` returns `[]const u8`.
9. **Allocators shipped.** Stage 1 ships `heap.fixed` and `heap.arena`
   with last-block resize and remap. Page, debug, and general-purpose
   allocators are stage 2. The user approved a general-purpose allocator
   for stage 2 on 2026-12-29; it is not part of stage 1.
10. **Must-consume allocation handles: open.** Whether allocation results
    should be must-consume handles that the compiler tracks to a matching
    free is an open language decision. It is not implemented, and nothing
    in stage 1 should be read as promising it.

## Why

The guarantee has to match the model. A manual allocator without ownership
tracking cannot promise that safe-looking code never corrupts memory, and
claiming otherwise would make every other safety statement in the docs
suspect. Stating the checked part precisely, and naming the contract part
as a contract, keeps both halves honest and testable.

## Consequences

- D-MEM-2 is amended to the context pointer plus four slots, with the raw
  vtable behind `unsafe`.
- D-MEM-8 is amended from allocator-boundary zeroing to helper-boundary
  zeroing with unsafe uninitialized forms.
- D-MEM-7 gains a stage 2 supersession note for page, debug, and the
  approved general-purpose allocator.
- Docs and book chapters state the exact guarantee instead of zero UB.
