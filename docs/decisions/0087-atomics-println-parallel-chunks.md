# 0087: Atomics, synchronized println, parallel_chunks

Status: Accepted (user approval 2026-12-29)

## Context

Decision 0086 classified what may cross threads and specified
synchronized `fmt.println` and `thread.parallel_chunks` without
building them. The sync design then proposed the full primitive
set. The user approved building atomics, synchronized `println`,
and `parallel_chunks` first, with the parallel cases defined, and
sent `Mutex(T)`, `RwLock(T)`, and `Frozen(T)` back for design
fixes. Channels, `Once`, `Semaphore`, `WaitGroup`, and `Condvar`
need full designs before code. None of those are built here.

## Decision

- **Atomics are concrete types** in `stdlib/sync/index.va`:
  `AtomicBool`, `AtomicU8`, `AtomicU32`, `AtomicU64`,
  `AtomicUsize`, `AtomicI32`, `AtomicI64`, `AtomicIsize`,
  `AtomicPtr`, plus `sync.fence`. No generic atomic, no lock
  fallback: each operation is one LLVM atomic instruction at
  natural alignment, and a 64-bit atomic on a target with smaller
  pointers is a compile error.
- **Ordering is explicit and checked.** Every operation takes a
  `sync.Ordering` written as a variant at the call site. Invalid
  orderings for the operation (release load, acquire store,
  relaxed fence, compare-exchange failure stronger than success)
  and orderings passed through a variable are compile errors.
- **Sharing is by address.** An atomic stays at one address while
  threads use it: `const shared = &counter` captured by
  `thread.scope` children, which the scope joins before the
  storage ends. Copying the atomic value makes a separate object.
  A pointer to a concrete atomic type is internally synchronized
  for scope-child crossing checks; unscoped spawn still cannot
  take it.
- **Each `fmt.println` and `fmt.eprintln` call is one synchronized
  unit**, newline included. Arguments evaluate before the output
  lock is taken, so nested printing in an argument cannot
  deadlock and user code never runs under the lock. `fmt.print`,
  `fmt.eprint`, and general `io.Writer` output are not
  synchronized.
- **`thread.parallel_chunks(T, U, input, output, workers, f)`**
  returns `void | PanicError`. Both element types must classify
  as safe to cross threads; the worker must be a named function
  or a closure literal with safe captures. Unequal lengths and
  overlapping input/output storage panic before any worker
  starts. Empty input succeeds without calling the worker.
  `workers == 0` runs the worker once on the calling thread and
  a panic there propagates. With `workers >= 1` every chunk runs
  on a worker thread, a worker panic returns
  `PanicError.Panicked` after all workers are joined, and
  finished chunks keep their writes. The caller waits; no thread
  pool is kept; the unsafe slice splitting stays inside the
  library.
- **Join waits for real thread exit.** The clone runtime uses
  `CLONE_CHILD_SETTID`/`CLONE_CHILD_CLEARTID`; join and scope exit
  wait for the kernel to clear the child tid before freeing the
  child's stack, TLS, and state. Waiting only for the done flag
  raced the child's return path on its own stack and segfaulted
  under sequential spawn/join. Detached clone-thread state is
  reaped after exit instead of freed by the exiting thread.

## Consequences

Shared counters and data-parallel transforms are expressible in
safe code. Shared mutable state beyond an atomic still is not:
mutexes, frozen values, and channels remain design work, and the
docs keep saying the no-UB promise is not fully met.
