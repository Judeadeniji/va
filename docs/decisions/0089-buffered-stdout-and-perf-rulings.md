# 0089: Buffered stdout and performance rulings

Status: accepted and implemented 2026-12-29 (user approved the
recommendation: faster and safer).

## Decision

- Stdout is buffered: line-buffered when it is a terminal,
  block-buffered (8192 bytes) otherwise. It is flushed on normal
  exit, on error return from `main`, before a panic message, when
  the buffer fills, on a newline to a terminal, and by an explicit
  `io.flush_stdout()` or the `io.stdout()` writer's `flush`. Each
  `fmt.println` stays atomic under the synchronized-println lock.
  Stderr is never buffered, and writing to stderr first flushes stdout, so the two streams stay in program order. Raw fd writes that bypass `fmt` and
  `io.stdout()` can overtake buffered bytes; flush first when
  ordering against them matters.
- No implicit thread-local GPA cache. The GPA stays shared and
  correct (stats accurate, `deinit` accounts for everything);
  speed comes from explicit arena or thread-local allocators the
  program owns. Do not re-propose an implicit cache.
- Release-safe vectorization only where bounds and overflow are
  proven; no float reassociation in release-safe.
- `noalias` for slice parameters only as an explicit
  programmer-written annotation, never assumed. The annotation
  surface still needs design before implementation. (The internal
  calling convention marking its own caller-copy transport
  `noalias` is a separate, compiler-proven fact.)

The zero-UB promise is not fully met yet; nothing here changes
that status.
