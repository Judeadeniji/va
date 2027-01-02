# 10 — Concurrency

**Status:** Working draft. Nothing here is ratified.

## Scope

Threads, synchronization, atomics, and message passing. Async/await and
function coloring are non-goals. Lightweight M:N tasks and an integrated
netpoller are deferred post-v0.1; `v0.1` uses 1:1 OS threads.

## Model

### D-CON-1 — Concurrency Execution Model & Lightweight Tasks

**Accepted (user-ratified 2026-12-21, amended).** In `v0.1`, VA executes concurrency exclusively via **1:1 OS threads** (`thread.spawn`, `thread.scope`, `Channel`, `backdrop.Backdrop`) with zero hidden background runtime (D-CON-12, D-STD-10). Color-free lightweight M:N tasks and an integrated netpoller (`epoll`/`kqueue`/`IOCP`) are deferred post-`v0.1` and — consistent with D-CON-12 — must be hosted inside an **explicitly instantiated, `mem.Allocator`-backed `Executor`** with an explicit lifecycle, never a hidden global scheduler and never `async`/`await` function coloring.

**Amended 2026-12-21: see D-CON-15.**

**Rules:**

- **`v0.1` 1:1 OS thread model (D-STD-10 / D-CON-12):** `v0.1` ships OS-thread concurrency only (`thread.spawn`, `thread.join`, `thread.scope`, `Channel`, `backdrop.Backdrop`, and `sync` primitives). No user-space task scheduler, stack-switching runtime, or background worker pool is started implicitly or shipped in `v0.1`.
- **Post-`v0.1` explicit M:N `Executor` and color-free execution (D-CON-12):** When lightweight M:N tasks land post-`v0.1`, tasks execute in true parallel across worker OS threads owned by an explicitly constructed `Executor` (accepting an explicit `mem.Allocator` and torn down explicitly via `exec.deinit()`), never a global background daemon. VA uses **no `async`/`await` and no function coloring**: ordinary VA functions run on tasks, and blocking runtime operations (`Channel` receive/send, socket I/O) park the task on the `Executor` without blocking the underlying OS worker thread. Runtime allocation never parks a task while holding a synchronization lock.
- **Netpoller deferred alongside `net` (D-STD-10):** The integrated OS event reactor (`epoll` on Linux, `kqueue` on macOS/FreeBSD, `IOCP` on Windows) is deferred post-`v0.1` alongside the `net` package and attaches to the explicit `Executor` rather than a hidden global thread.
- **Structured `thread.scope` and cross-task borrowing (D-CON-8 / D-MEM-14):** `thread.scope` spawns lexically bounded child tasks/threads that join deterministically before scope exit (D-CON-8). Cross-task borrowing of caller lexical/call-frame memory (D-MEM-14) remains forbidden in safe code (D-CON-8); spawned tasks receive owned/value arguments (D-ERR-10) so frame lifetimes never cross thread stacks unsafely.
- **Task stacks and explicit allocation (D-MEM-7 / D-MEM-10):** `v0.1` OS threads use standard OS-managed thread stacks (with an optional explicit stack-size configuration). Post-`v0.1` M:N task control blocks, task stacks, and work-stealing queues allocate exclusively from the `Executor`'s explicit `mem.Allocator` (never a hidden global allocator), surfacing OOM via `AllocError` (D-MEM-10).
- **Panic boundaries, data races, and debug tracking (D-ERR-13 / D-SAF-12 / D-CON-6):** Panics unwind only to the enclosing task/thread boundary with LIFO `defer` execution and surface at `join()` as a `T | E` panic tag (D-ERR-13, D-ERR-4). Data-race freedom in safe code is the D-CON-6 rule, but the promise is not yet met: Send/Sync enforcement is a named gap, checked operations panic, and manual allocator ownership is a contract, so safe VA code can still double free and use freed memory (decision 0081). `mem.heap.debug` (D-MEM-7) detects cross-thread double-frees and frees directed to the wrong allocator.
- **Blocking FFI (`#[blocking]` attribute deferred post-`v0.1`):** In `v0.1`'s 1:1 OS thread model, blocking `extern` calls naturally block only their own OS thread without stalling sibling threads. Marking blocking foreign functions at declaration time with `#[blocking]` (using VA's `#[]` attribute syntax; `@` is reserved for compiler intrinsics) so the M:N `Executor` hands off the worker thread before entering C FFI is deferred post-`v0.1` with the `Executor`.

**Options considered:**

- **Option A (Selected — Amended):** 1:1 OS threads in `v0.1`; color-free lightweight M:N tasks, netpoller, and `#[blocking]` FFI handoff deferred post-`v0.1` inside an explicit `mem.Allocator`-backed `Executor`.
- **Option B:** Ship a global M:N work-stealing runtime and netpoller in `v0.1` *(Rejected — conflicts with D-CON-12 no-hidden-pool rule, D-STD-10 deferred networking, and zero-hidden-allocation `v0.1` scope)*.
- **Option C:** Permanently restrict VA to 1:1 OS threads with no M:N task runtime *(Rejected — forecloses high-concurrency color-free networking ergonomics when `net` lands post-`v0.1`)*.

**Why.** Preserves VA's zero-hidden-runtime and explicit-allocator invariants in `v0.1`, avoids delaying the `v0.1` compiler for user-space stack switching and OS netpollers, and gives post-`v0.1` networking a clean, color-free, allocator-explicit M:N execution model.

**Costs.** `v0.1` concurrency scales at OS-thread granularity until the post-`v0.1` `Executor` and `net` packages land.

**Reconciliations.** Aligns with D-CON-12 (no hidden pools; explicit allocator/lifecycle for any M:N runtime), D-STD-10 (`v0.1` `thread` scope and deferred `net`), D-CON-8 (structured scope and owned task arguments), D-MEM-7 / D-MEM-10 / D-MEM-14 (explicit allocation and frame isolation), D-ERR-13 (task-bounded panics), D-SAF-12 / D-CON-6 (data-race rule, promise not yet met), and `#[]` attribute syntax.

### D-CON-2 — Spawning

**Accepted (user-ratified 2026-12-21).** `spawn` takes a function and an
argument tuple, returns a `JoinHandle`. `join()` returns the task's result or a
returned error; a panicked task's `join()` returns `T | E` with a panic tag
(D-ERR-13). A panic in the main task, or in a task nobody joins, prints a
backtrace and exits with code 101. `detach()` exists for fire-and-forget tasks
and is a lint trigger.

**Amended 2026-12-21: see D-ERR-13.**
**Amended 2026-12-21: see D-CON-15.**

**Implicit join during unwinding (Accepted, user-ratified 2026-12-21):**

- When a task unwinds while holding an unconsumed `JoinHandle(T)`, the runtime
  joins that child before continuing to unwind. This is the only implicit
  consume.
- **Warning:** this join blocks the unwind. Unwinding cannot continue until the
  child exits.
- If the child panics during this join, its panic is discarded.
- **Proposed, not yet ruled on:** If the child received a `Backdrop`
  (D-CON-15), the runtime cancels it before joining.

**Why.** A handle that must be joined or explicitly detached makes task
lifetime visible in the source, the same way `defer` makes memory lifetime
visible. `spawn` takes no implicit allocator. A task that allocates is given one
explicitly. A task that needs none is provably out-of-memory-free. Memory
handed between tasks transfers ownership, and the receiver frees it. Shared
allocators must support freeing from a different thread than the one that
allocated. Allocation never parks a task while it holds a lock. Must-consume
checking is performed by D-CTL-9.

**Depends on:** D-SAF-12 (Accepted (user-ratified 2026-12-21)) and D-CON-6 (Accepted (user-ratified 2026-12-21)).

**Open sub-questions (Proposed):**

- **2.** API naming and placement (D-STD-10 / D-CON-1): confirm the API is
  `thread.spawn` returning `thread.JoinHandle`, with `join()`/`detach()`
  methods, and whether `thread.join` is a free function or only a handle
  method.
- **3.** Typing under no generics (D-TYP-21): confirm how `JoinHandle(T)` and
  `join()` are typed — a compiler-provided built-in parameterized type,
  type-erased with a caller-provided result slot, or deferred until generics.

### D-CON-3 — Synchronization primitives

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `Mutex`, `RwLock`, `Condvar`, `Once`, `Semaphore`, and `WaitGroup`. Locks are values, not globals; there is no implicit lock on any data structure. Blocking on a lock parks the task, not the OS thread. Holding a lock across a park point (channel, I/O) is forbidden or linted. Locks are created in place and require no allocator. A lock shared between tasks lives in explicit or static memory and must outlive every task using it. No lock poisoning: a panic while holding a lock does not poison it; the next locker gets the lock and whatever state the panicking thread left behind. Rationale: poisoning turns every panic into a second failure mode and makes recovery code impossible to write. The cost is that a panic mid-update can leave inconsistent data, which is a bug the program has to handle anyway.

**Open sub-questions.** Is `Mutex(T)` a lock that owns data (Rust), or a bare
lock (C, Go)? (Proposal: bare lock in v0, because owning data requires the
borrow checker to be useful.)

### D-CON-4 — Atomics

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The `sync` package provides concrete atomic types with no generics in v0: `AtomicBool`, `AtomicU8`, `AtomicU32`, `AtomicU64`, `AtomicUsize`, `AtomicI32`, `AtomicI64`, `AtomicIsize`, `AtomicPtr`. Separate types, no size parameter. Operations: `load`, `store`, `swap`, `compare_exchange` (strong and weak), `fetch_add/sub/and/or/xor`, and `fence`. Memory ordering is a required argument on every operation, with no default. Invalid orderings (acquire store, release load, bad failure ordering) are compile errors. An atomic type unsupported on the target is a compile error, never a lock-based fallback. Shared atomics live in explicit or static memory and must outlive every task using them.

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

### D-CON-6: Shared mutable state across threads requires `unsafe`; data-race freedom not yet enforced

**Status:** Accepted (user-ratified 2026-12-21) for the rule, Option A. The mechanism section is **Proposed**.

**Depends on:** D-SAF-12 (Accepted (user-ratified 2026-12-21)).

**What it decides:** The rule is that safe VA code must not construct a data race, and any operation, mutable global, or pointer transfer that permits unsynchronized shared mutable state across threads requires `unsafe`. That is a promise, not a present fact: the no-UB and data-race-freedom promise is not yet met, Send/Sync enforcement is a named gap, checked operations panic, and manual allocator ownership is a contract, so safe VA code can still double free and use freed memory (decision 0081). Unsynchronized concurrent access with at least one write is undefined behavior. UB is defined at the language level. LLVM's memory model is the current backend's realization (D-CMP-3), not the definition.

**Ruled (Accepted, user-ratified 2026-12-21):** In safe code, `thread.scope` children may borrow only: (a) `const` bindings whose type contains no pointer, slice or many-pointer, and (b) `str` values that refer to static data (string literals and module-level `const`). Everything else is passed by copy, through a sync primitive (D-CON-3/4/5), or requires `unsafe`. Type-level read-only pointers (`*const T`) are not added in v0.1. Read-only slices (`[]const T`) were added later, in mem stage 1 (2026-12-29, decision 0081), as a view that cannot be written through; the borrowing rule above is unchanged, because a read-only view does not stop a mutable alias elsewhere from writing. a read‑only view does not stop a mutable alias elsewhere from writing, and D-MEM‑5 has no aliasing rules. Record this as an open sub‑question (Proposed).

**Mechanism (Proposed):**
- Values are copied across threads (D-MEM-9), not moved. A type containing a mutable pointer, slice or many-pointer cannot be passed to `thread.spawn` or `thread.spawn_alloc` in safe code. This is a structural type check, not borrow checking.
- Built-in sync types (`Mutex`, `RwLock`, `Condvar`, atomics, `Channel`) are exempt.
- Module-level `var` reachable from a spawned function must be `#[thread_local]`, atomic, or behind a `Mutex`. Otherwise access requires `unsafe`.
- A stack‑linked `Backdrop` (D-CON-15) crossing into `thread.scope` children is the one named exception to "no cross-thread frame references". It is read‑only for children and unlinked by the parent's `defer`.
- Cost: borrowing a mutable buffer or slice in a scope needs a sync wrapper or `unsafe`.

**Supplemental diagnostics:** lints, `mem.heap.debug` (D-MEM-7, D-MEM-13) and optional race instrumentation. They are not the guarantee.

**Options:** A (selected) gate shared mutable state behind `unsafe`. B (rejected) races are UB in safe code, violates D-SAF-12. C (rejected) borrow checker and Send/Sync, conflicts with D-VIS-3. D (rejected) races as runtime traps, per-access cost (Pillar 1).

**Open sub-questions (Proposed):** (1) read‑only pointers or slices, and whether a type‑level `*const`/`[]const` story can be added later; (2) is the structural check precise enough for nested types and unions; (3) is this a Send/Sync system under another name? Compare and report.

**Previous wording (Proposed (2026-12-20)):**
```
Concurrent unsynchronized access where at least one access is a write is undefined behavior. The compiler does not enforce this in v0: there is no `Send`/`Sync` marker system and no borrow checker to lean on. The existing array/slice syntax rules already constrain sharing; no `#[shared]` marker is needed. The documentation states the rule, the linter warns on obvious cases, and the debug allocator can be extended with a race detector later.
```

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
- **Q-CON-5** (Closed 2026-12-20 by D-CON-12; final 2026-12-21) Is there a thread pool in `std`, or is that a library concern? External packages; `thread` stays minimal and never spawns hidden background worker threads.

## Cross-references

- Memory ordering interacts with [07 Memory](07-memory.md) and
  [11 Systems access](11-systems-access.md) (volatile, fences).
- Panic behavior across threads: [17 Runtime](17-runtime.md).
- `defer` and locks: [04 Control flow](04-control-flow.md).
