# 0078: Stdlib Phase 6 hosted packages, named function values, cpu_count

Status: Accepted (implemented 2026-12-29)

## Context

Phase 5 shipped the freestanding core. Three debts were recorded:
named functions used as values had the wrong calling convention,
reserved bare method names were intercepted by codegen magic, and
`fmt.buf_print`/`frame_print`/`alloc_print` were unimplemented.
The hosted layer (fs, os, process, thread/backdrop surface, clock
reads) did not exist as VA source.

## Decision

- A named function used as a value lowers to an env-first thunk, so
  it has exactly the closure value shape. Direct calls keep the
  plain convention. Stdlib vtable thunks written as closure
  workarounds are replaced by named function values.
- Bare-name codegen magic is scoped by receiver type: user methods
  named `check`, `close`, `cancel`, `join`, and friends are ordinary
  methods. A real imported method wins over the compiler surface
  table in method resolution.
- `fmt.buf_print` (overflow is an error), `fmt.frame_print`
  (8192-byte frame buffer, truncation past that is a recorded
  limitation), and `fmt.alloc_print` (grows through the caller's
  allocator) are implemented. `fmt.write`/`writeln` accept any
  `io.Writer`, formatting through a frame buffer into one vtable
  write; output past 8192 bytes truncates on that path too.
- Hosted packages are real VA under `stdlib/`: `fs`, `os`,
  `process`, `thread`, `backdrop`, plus `io.stdin()`/`stdout()`/
  `stderr()` and `time.now_monotonic()`/`now_wall()`. Blocking
  functions take `backdrop.Backdrop` first. `thread.spawn` and
  `thread.scope` remain compiler forms; the rest of the surface is
  VA. The runtime helpers are semantic `__va_host_*` functions over
  raw Linux syscalls (x86_64 and aarch64), no libc. Other targets
  return errors from hosted calls until their platform layer lands.
- `os.cpu_count(): usize` counts the scheduler affinity mask
  (`sched_getaffinity`), so container limits are reflected, and
  falls back to 1 when the mask cannot be read. There is no libc
  `sysconf` to fall back to; that is the point of the runtime.
  `thread.worker_count()` returns the same number for sizing
  scoped workers. No thread pool is added: the no-hidden-pool
  design stands, and the book teaches the scope spawn pattern.
- `process` ships despite the earlier post-v0.1 deferral, at user
  direction: direct exec, no shell, no PATH search, wait returns
  the exit code or a negative signal number. `net` stays deferred
  by design.
- `io.stdout` as a bare value remains a `fmt.write` target form;
  the value form is `io.stdout()`.

## Remaining debt

- Frame-buffer formatting truncation (frame_print, general
  fmt.write) instead of growth or an error.
- Hosted layer beyond Linux; aarch64 process spawn (fork is not in
  the aarch64 syscall set used here, needs clone).
- Buffered io, heap page/debug allocators, `sync`, `testing`,
  `debug`, editor support beyond basics, and SIMD, all as recorded
  before.
