# 0086: Data-race classification; what may cross threads

Status: Accepted (user rulings 2026-12-29)

## Context

Safe code could construct data races (UB ledger O10): a
`thread.scope` child capturing a mutable slice while the parent
wrote it, a shared struct pointer, a shared single-threaded
allocator, and a function value whose captures the type does not
show, passed through a parameter. D-CON-6 already rules that safe
code cannot construct a data race and that scope children borrow
only `const` bindings with no pointer/slice in the type plus static
`str`. This decision records the mechanism and the user's rulings
on the open points.

## Decision

- **Capture classification only.** No parent-write check: it tracks
  named roots, not aliases, so it cannot make a later relaxation
  sound. The capture itself is illegal when it could race, whether
  the child reads or writes.
- A value crosses a thread boundary in safe code only if every byte
  reachable from it is copied with no mutable storage behind it,
  immutable static data, transferred once under must-consume, or
  internally synchronized. Classification is structural over the
  type (private fields count, generic instantiations classify per
  instantiation), with a short exemption list. Slices (including
  `[]const`), pointers (including `?*T`), non-static `str`,
  containers, `io.Reader`/`Writer`, and frame `backdrop.Backdrop`
  outside scope children do not cross. A potential race in safe
  code is a compile error (E0514) naming a fix. Races through
  `unsafe` or FFI remain undefined behavior, and the docs say so.
- **Allocator thread-safety lives in the type.** Concrete
  thread-safe allocator types cross; the erased `mem.Allocator`
  does not, because its class is not in the type.
- **Function values:** a function type does not show its captures.
  A function value may cross only if the compiler knows its
  captures are safe: a named function, or a closure literal whose
  captures classify. A function value arriving through a parameter
  or a struct field is rejected in safe code.
- The crossing rule applies to spawn arguments and captures, join
  results, and (when built) values put into `Mutex`, channels, and
  `Frozen`. Containers cross by copy or channel for now; revisit
  with allocation handles.
- **Globals:** mutable module globals already require `unsafe` at
  every access, including inside named functions a child calls, so
  indirect calls cannot launder a global access into safe code.
  A spawned function that touches a mutable global contains an
  `unsafe` block at the access, which is the assertion site.
- Each `fmt.println` call is synchronized, so lines do not
  interleave (specified here; runtime lock is follow-up work and
  is not claimed done until tested).
- `thread.parallel_chunks` is the designed safe data-parallel
  form: workers share a read-only input, each gets a separate
  output chunk, the caller waits, input/output overlap panics,
  the worker function follows the capture rule, and any `unsafe`
  stays inside the library. Design in the sync design note; not
  built in this slice.

## Consequences

Programs that shared mutable state stop compiling in safe code;
that breakage is the point. The shared-mutable program becomes
expressible again through `sync` (`Mutex(T)`, `Frozen(T)`,
atomics, channels), designed next, no code yet. Until `sync`
exists and the remaining ledger items close, docs keep saying the
no-UB promise is not fully met.
