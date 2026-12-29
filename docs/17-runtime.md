# 17 — Runtime

**Status:** Working draft. Nothing here is ratified.

## Scope

What happens between the operating system loading a VA binary and `main`
returning: entry point, startup, exit codes, panic behavior, arguments, and
environment. The design goal is that there is almost nothing here.

## Entry point

### D-RUN-1 — `main`

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20;
amended 2026-12-29 for explicit return, decisions/0070).**

```
fn main(): void { ... }
fn main(): void | error { ... }  // or void | SomeErrorEnum
fn main(): i32 { ... }           // explicit exit code
```

`main` takes no arguments; arguments come from `std.os.args()`. The compiler
accepts exactly these three signature shapes (`void`, `i32`, and
`void | E` where `E` is `error` or a declared error enum) and rejects
anything else with a clear message. `main` is public.

Return behavior follows D-CTL-5. A `void` main may fall off the end or use
bare `return`, and the process exits 0. An `i32` main must `return` its
exit code on every path; falling off the end is the missing-return compile
error, since the last expression is never returned automatically. In a
`void | E` main, bare `return`, `return void`, and falling off the end all
return the `void` success value and exit 0. Returning an error (including
one propagated with `?`) prints `error: main returned an error` and exits
with code 1.

**Why.** Arguments as a global function call keeps `main`'s signature free to
encode the exit-code and error behavior, which is what callers actually care
about.

**Alternatives.** `fn main(argc: i32, argv: [*][*]u8): i32` (C). Rejected: it
exposes the ABI to every program and forces manual argument decoding.

### D-RUN-2 — Startup

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The binary links a small startup object that:

1. Sets up the stack guard (if the platform requires it).
2. Initializes thread-local storage.
3. Runs module-level initializers in dependency order.
4. Calls `main`.
5. Flushes and exits.

There is no runtime initialization of a GC, no scheduler, and no thread pool.
`#[no_rt]` on `main` (or a `no_rt` build mode) skips steps 1–3 for freestanding
targets.

**Why.** Startup cost should be measurable in microseconds and describable in
one paragraph.

### D-RUN-3 — Exit codes

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).**

| Code | Meaning |
| --- | --- |
| 0 | success |
| 1 | error returned from `main` or test failure |
| 2 | usage error (bad CLI arguments) |
| 101 | panic (Rust-compatible value, so tooling expectations match) |

**Open sub-questions.** Should panic exit with 101 or with the signal that
caused it? (Proposal: 101; unrecovered panics print a backtrace and exit after
task-boundary unwinding, per D-ERR-13.)

### D-RUN-4 — Panics

**Accepted (user-ratified 2026-12-21).**
running `defer` blocks in LIFO order; `join()` returns `T | E` with a panic tag
(D-ERR-13). Exit code 101 applies only to an unrecovered panic—in the main task
or in a task nobody joins—which prints the backtrace and exits:

```
thread 0 panicked at src/main.va:12:5
index out of bounds: the len is 3 but the index is 5

stack backtrace:
   0: main.foo
   1: main
```

Backtrace detail is controlled by `VA_BACKTRACE=0|1|full`, defaulting to
`1`.

**Why.** A panic message without a location is a support ticket. The
environment variable follows the convention users already know.

**Amended 2026-12-20 to match D-CTL-8.**
**Amended 2026-12-21: see D-ERR-13.**

### D-RUN-5 — Arguments and environment

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `std.os.args()` returns `[]str` including the program name at
index 0. `std.os.env(name)` returns `?str`; `std.os.env_all()` iterates.
Invalid UTF-8 in arguments is replaced lossily and a warning is printed once,
unless `std.os.args_raw()` is used.

**Open sub-questions.** Is there an `OsString` type for exact bytes? (Proposal:
deferred unless Windows support lands.)

### D-RUN-6 — Signals and cleanup

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** No `atexit` hooks and no signal handlers registered by the
runtime by default. `std.os.signal` installs a handler explicitly. `defer` at
the top of `main` is the cleanup mechanism for normal exit; a `SIGKILL`
skips it, and the documentation says so.

**Why.** A runtime that installs handlers you did not ask for makes embedded
use and `exec`-style programs harder.

**Amended 2026-12-20 to match D-CTL-8.**

## Open questions

- **Q-RUN-1** (Closed 2026-12-20 by D-MEM-12) Is there a `no_std`/freestanding mode with no startup object at
  all, and what does `main` become?
- **Q-RUN-2** (Closed 2026-12-20 by D-VIS-6, D-SYS-3) The runtime does
  not depend on libc by default; libc is linked only when the program uses C
  interop.
- **Q-RUN-3** (Closed 2026-12-20 by D-VIS-6, D-SAF-3) Are module-level initializers allowed to fail, and what happens
  if one does?
- **Q-RUN-4** (Closed 2026-12-20 by D-CTL-8) Is there a way to get a panic hook (a user function called before
  the message is printed)?
- **Q-RUN-5** (Closed 2026-12-20 by D-VIS-6, D-CMP-5) How large is the smallest hello-world binary, and is that a
  tracked number?

## Cross-references

- Panics and error returns: [06 Errors](06-errors.md).
- Startup and libc: [11 Systems access](11-systems-access.md).
- Debug info for backtraces: [14 Tooling](14-tooling.md).
- Exit codes for the CLI: [14 Tooling](14-tooling.md).