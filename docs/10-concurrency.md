# 10 — Concurrency

**Status:** Working draft. Nothing here is ratified.

## Scope

Threads, synchronization, atomics, and message passing. Async/await, green
threads, and structured concurrency are discussed as non-goals or future work.

## Model

### D-CON-1 — Lightweight tasks

**Proposed (2026-12-20).** Concurrency is lightweight tasks multiplexed over a
work-stealing pool of OS threads, with an integrated netpoller
(epoll/kqueue/IOCP). Tasks run truly in parallel. There is no async/await and
no function coloring. Blocking operations (channel receive, socket read,
accept) park the task from any function without blocking the OS thread.
Allocation never parks a task while it holds a lock. Blocking foreign calls are
marked at the extern declaration and run without stalling other tasks. Scoped
borrowing across tasks (structured scope) is deferred along with borrow
tracking. Debug allocators detect cross-thread double frees and frees to the
wrong allocator.

### D-CON-2 — Spawning

**Proposed (2026-12-20).** `spawn` takes a function and an argument tuple,
returns a `JoinHandle`. `join()` returns the task's result or a returned error;
a panicked task's `join()` returns `T | E` with a panic tag (D-ERR-13). A panic
in the main task, or in a task nobody joins, prints a backtrace and exits with
code 101. `detach()` exists for fire-and-forget tasks and is a lint trigger.

**Amended 2026-12-21: see D-ERR-13.**

**Why.** A handle that must be joined or explicitly detached makes task
lifetime visible in the source, the same way `defer` makes memory lifetime
visible. `spawn` takes no implicit allocator. A task that allocates is given one
explicitly. A task that needs none is provably out-of-memory-free. Memory
handed between tasks transfers ownership, and the receiver frees it. Shared
allocators must support freeing from a different thread than the one that
allocated. Allocation never parks a task while it holds a lock.

### D-CON-3 — Synchronization primitives

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `Mutex`, `RwLock`, `Condvar`, `Once`, `Semaphore`, and `WaitGroup`. Locks are values, not globals; there is no implicit lock on any data structure. Blocking on a lock parks the task, not the OS thread. Holding a lock across a park point (channel, I/O) is forbidden or linted. Locks are created in place and require no allocator. A lock shared between tasks lives in explicit or static memory and must outlive every task using it. No lock poisoning: a panic while holding a lock does not poison it; the next locker gets the lock and whatever state the panicking thread left behind. Rationale: poisoning turns every panic into a second failure mode and makes recovery code impossible to write. The cost is that a panic mid-update can leave inconsistent data, which is a bug the program has to handle anyway.

**Open sub-questions.** Is `Mutex(T)` a lock that owns data (Rust), or a bare
lock (C, Go)? (Proposal: bare lock in v0, because owning data requires the
borrow checker to be useful.)

### D-CON-4 — Atomics

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The `atomic` package provides concrete atomic types with no generics in v0: `AtomicBool`, `AtomicU8`, `AtomicU32`, `AtomicU64`, `AtomicUsize`, `AtomicI32`, `AtomicI64`, `AtomicIsize`, `AtomicPtr`. Separate types, no size parameter. Operations: `load`, `store`, `swap`, `compare_exchange` (strong and weak), `fetch_add/sub/and/or/xor`, and `fence`. Memory ordering is a required argument on every operation, with no default. Invalid orderings (acquire store, release load, bad failure ordering) are compile errors. An atomic type unsupported on the target is a compile error, never a lock-based fallback. Shared atomics live in explicit or static memory and must outlive every task using them.

### D-CON-5 — Message passing

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Concrete channels, for the same reason:

```
Channel        bounded or unbounded queue of word-sized values (`usize`,
               pointers, handles) with `send`, `recv`, `try_send`,
               `try_recv`, `close`
BytesChannel   the same, carrying variable-length byte messages
```

`select` over multiple channels is planned but not in v0. A typed channel for
an arbitrary `T` arrives with generics; until then the idiom is to send an
index or an owned pointer and cast on receipt, so the cast is visible.

**Why.** Channels are the concurrency primitive that composes without shared
state, and a word-sized message covers both "share an index" and "transfer
ownership of a pointer".

## Safety

### D-CON-6 — Data races are undefined behavior

**Proposed (2026-12-20).** Concurrent unsynchronized access where at least one access is a
write is undefined behavior. The compiler does not enforce this in v0: there is
no `Send`/`Sync` marker system and no borrow checker to lean on. The existing
array/slice syntax rules already constrain sharing; no `#[shared]` marker is
needed. The documentation states the rule, the linter warns on obvious cases,
and the debug allocator can be extended with a race detector later.

### D-CON-7 — Thread-local storage

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `#[thread_local]` attribute on a module-scope `var`:
`#[thread_local] var counter: u32 = 0`. Access is a normal variable read; the
runtime uses the platform's TLS mechanism. `@` is reserved for compiler
intrinsics alone. Thread-local destructors are not supported in v0; use an
explicit registry if needed.

## Open questions

- **Q-CON-1** (Closed 2026-12-20 by D-CON-8) Is there structured concurrency (a `scope` block that joins all
  children), or is every spawn manually joined?
- **Q-CON-2** (Closed 2026-12-20 by D-CON-9; amended 2026-12-21) How do panics interact with `join`? A panicked task's `join()` returns `T | E` with a panic tag (D-ERR-13). Amended 2026-12-21: see D-ERR-13.
- **Q-CON-3** (Closed 2026-12-20 by D-CON-10) Is there cancellation, and how does a blocked thread observe it?
- **Q-CON-4** (Closed 2026-12-20 by D-CON-11) Are atomics lock-free on every supported target, and what happens
  when they are not?
- **Q-CON-5** (Closed 2026-12-20 by D-CON-12) Is there a thread pool in `std`, or is that a library concern?

## Cross-references

- Memory ordering interacts with [07 Memory](07-memory.md) and
  [11 Systems access](11-systems-access.md) (volatile, fences).
- Panic behavior across threads: [17 Runtime](17-runtime.md).
- `defer` and locks: [04 Control flow](04-control-flow.md).
