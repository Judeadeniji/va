# 0077: Standard library Phase 5 start

Status: Accepted (user cleared the stdlib gate 2026-12-29; type
functions landed first, then this slice).

## Decision

The freestanding standard library core is real VA source under
`stdlib/<pkg>/index.va`, loaded by the driver as ordinary modules
with the package name as canonical identity, so nominal types are
`mem.Allocator`, `io.Writer`, and so on. The driver finds the
stdlib root through `$VA_STDLIB_DIR`, relative to the executable,
or `./stdlib`. Packages without source yet (`fs`, `os`, `sync`,
`testing`, `debug`, `sys`, `thread`, `backdrop`, `builtin`) stay
compiler-backed through the existing surface table, and hosted or
compiler-checked members (`fmt.println`, `io.stdout`) coexist with
the real package sources through surface fallback.

Packages in this slice: `mem`, `heap` (fixed and arena), `io`,
`fmt` helpers, `collections`, `math`, `time`, and `string`. Each
package carries its own test block; run `va test
stdlib/<pkg>/index.va` per package, since test discovery covers
the entry file.

## API choices recorded

- Vtables take an explicit context pointer: `Allocator` operations
  are `fn(ctx: *u8, ...)`, called as `alloc.alloc(alloc.ctx, len,
  align)` or through `mem.alloc_bytes(&alloc, len, align)`. The
  earlier `self: *Allocator` shape made escape analysis treat the
  allocator address as the provenance of every allocation.
- `collections.List(T)` and `collections.Map(K, V)` are type
  functions, superseding the concrete `IntList`/`StrMap` plan now
  that type functions exist. Storage is explicit: `list_on_buf` /
  `map_on_buf` over caller buffers, or `list_init` / `map_init`
  growing through a `mem.Allocator`. The `in_frame` mode is not
  implemented; there is no frame allocation mechanism yet.
- `Map` takes explicit hash and equality functions at
  construction; there is no default hash for an arbitrary key
  type. `str_map_on_buf` and `int_map_on_buf` cover common keys.
- The `fmt` print family stays compiler-backed because format
  strings are checked at compile time. The real `fmt` package
  provides buffer and writer helpers underneath.
  `fmt.buf_print`, `frame_print`, and `alloc_print` are not
  implemented yet.
- `math` float functions use range reduction plus polynomial or
  Newton iteration, about 1e-12 relative error, no libm. They are
  not correctly rounded.
- `time` is pure calendar and duration arithmetic. Reading a
  clock is hosted and deferred.

## Deferred

Heap debug and page allocators, buffered io wrappers, the full
fmt engine targets, `in_frame` collections, timezone data, and
freestanding hosted-import enforcement. Editor support and SIMD
remain sequenced after the stdlib is stable.
