# 0083 — Mem stage 2: heap allocators

Status: Accepted (user-approved 2026-12-29: complete mem in stages,
GPA in stage 2, stop and report after stage 2; stage 3 not started).

## What landed

- `heap.page()`: one OS mapping per allocation, stateless,
  thread-safe, no libc (Linux raw `mmap`/`munmap`/`mremap`
  syscalls, Windows `VirtualAlloc`/`VirtualFree`, macOS/FreeBSD
  `mmap` through the OS library). Alignment above the page size
  over-maps; the mapping base, length, and capacity are stored in
  a header immediately before the block and are never recomputed
  from the caller's length and alignment. Linux trims unused head
  pages at allocation and releases tail pages when a shrink
  crosses a page boundary. Windows keeps the mapping whole until
  free and releases it with `VirtualFree` at the exact stored
  base, because `MEM_RELEASE` allows no partial release.
  `heap.page_size()` reads the OS page size (Linux auxiliary
  vector, Windows `GetSystemInfo`).
- `heap.fixed`: unchanged contract, plus `remaining()` and
  `owns(ptr)`.
- `heap.arena`: growing chunk chain over a backing allocator
  (doubling to 1 MiB, dedicated chunk for large requests),
  `arena_reset` keeps chunks for reuse, `arena_reset_free`
  releases all but the first, `arena_deinit` releases all,
  `arena_reserved()` reports bytes held.
- `heap.gpa()`: size-class free lists (16 B to 32 KiB) carved
  from 64 KiB page chunks, page path above 32 KiB or alignment
  above 16, one futex-backed lock, thread-safe, empty chunks
  returned to the OS beyond one retained per class,
  `gpa_stats()` and `gpa_deinit()` (returns live count).
- `heap.debug(backing)`: records every allocation; detects double
  free, foreign free/operation, length and alignment mismatch,
  resize/remap of a freed block, canary corruption, and leaks at
  `debug_deinit`; poison fills (0xCD fresh, 0xAA freed) and guard
  canaries by default, configurable. Detection only: it reports
  contract violations and refuses or repairs the offending
  operation so the backing allocator is not corrupted by the
  mistake being reported. It does not prevent use-after-free
  through a stale slice and proves nothing about other inputs.
  The exact safety guarantee of decision 0081 is unchanged.
- `testing.failing(backing, n)`: fails allocation `n` and every
  later one; moving remaps count, in-place resize is never
  injected; counters exposed. The rest of the testing package
  (leak-checked test allocator, exhaustive OOM runner, property
  helpers) is not built yet.

Thread safety: `page` and `gpa` are thread-safe; `debug` locks
its bookkeeping and inherits its backing limits; `fixed`,
`arena`, and `testing.failing` are single-threaded. Freestanding
builds reject `heap.page`, `heap.page_size`, and `heap.gpa`.

## Verification and limits

Linux x86_64 is run-verified, including over-aligned
alloc/free/remap at 2x and 16x page size, a four-thread GPA
hammer, and the full heap program in all four optimize modes.
Windows, macOS, FreeBSD, wasi, and aarch64 are check-only for the
new paths and marked unverified; wasi page allocation returns
out-of-memory until a `memory.grow` layer exists. Consumer
migration to the typed helpers is stage 3 and has not started.

## Pruning bug found and fixed in this slice

The builtin pruning evaluator scalar-folded any field access to
its field name, so a runtime condition such as `xs.len == 0` was
folded as false and the taken branch was silently dropped. That
broke `mem.resize_slice`/`remap_slice`/`grow_slice` from an empty
slice, among other things. Scalar folding now applies only to
type-variant paths (`Color.Green`, `builtin.Os.linux`); runtime
field reads and module members never fold. A regression program
is in `test/e2e/heap.t`.
