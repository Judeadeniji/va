# 06 — Errors

**Status:** Working draft. Nothing here is ratified.

## Scope

How recoverable failures are represented and propagated, and what happens when
a program cannot continue. Exceptions are not in scope because they do not
exist.

## Model

### D-ERR-1 — Errors are values

**Status: Superseded (2026-12-20) by D-ERR-7.** The principle that errors are
values stands; the `!T` spelling is replaced by the error union `T | error`.
Original text follows.

There are no exceptions. A function that can fail returns an error union,
written `!T`:

```
fn read_config(path: str): !Config { ... }
```

The `!T` means "a `Config`, or an error from the function's error set". The
error set is an enum of error tags; it is inferred from the function body
unless written explicitly.

**Why.** Exceptions make control flow invisible at the call site and make
resource cleanup a language feature (`finally`). Error values keep every exit
path in the source, which is what systems code needs.

**Alternatives.** `(T, Error)` tuples (Odin, Go). Rejected: the compiler cannot
force you to look at the error, and `(v, _) = f()` becomes idiomatic.
Result types in the library (Rust's `Result<T, E>`). Rejected: `!T` is
syntactically lighter and can be special-cased by the compiler for
optimization.

### D-ERR-2 — Closed error sets

**Status: Superseded (2026-12-20) by D-ERR-8.** The `error enum` spelling is
replaced by `enum(error)`; declared error enums remain closed. Original text
follows.

An error set is an enum marked with the `error` modifier, with the ordinary
enum body, and is closed:

```
error enum FileError {
    FileNotFound,
    PermissionDenied,
    OutOfMemory,
}
```

The variants are the error tags. An ordinary enum is not an error set: only an
`error enum` takes part in `!T`, postfix `?`, `@is_error(x)`, and error-set
exhaustiveness. There is no separate `error Name` declaration or union alias.
A function's error set is the exact union of the tags it can produce. The set
is closed and part of the function's type; it is inferred from the body unless
written explicitly. A caller's set grows by union with the callee's set, but a
caller cannot add a new tag to the callee's set, and matching must be
exhaustive over a closed set.

**Why.** Error sets are enums, so they share enum declaration and variant
syntax instead of introducing a second declaration form. Being a special kind
of enum keeps ordinary enums out of the error machinery: exhaustiveness,
narrowing, and `?` apply only to types declared as error sets.

**Open sub-questions.** Is an explicit set required for public functions, so
that adding an error tag is a visible API change? (Proposal: yes for `pub`,
inferred for private, even though both are closed.) What is the spelling for an
explicit error set on a function type?

### D-ERR-3 — Propagation and handling

**Status: Accepted (2026-12-19); type spelling and narrowing amended
2026-12-20 by D-ERR-7 and D-ERR-8.** The earlier `try`/`catch` proposal was
rejected: it read like TypeScript-style exception-catching and made error
propagation look automatic. Errors are values; they do not bubble unless the
call site explicitly says so. `try` and `catch` are not keywords (D-SYN-5).
There is no `.unwrap()` or `.expect()`.

The call-site forms are postfix `?` to propagate and the `@is_error(x)` intrinsic
to check with type narrowing:

```
const f = fs.open(path)?          // propagate on error; yields the file

const result = fs.open(path)
if @is_error(result) {
    // result is narrowed to its closed error set
    switch result {
        case FileError.FileNotFound { ... }
        ...
    }
} else {
    // result is narrowed to File
    use(result)
}
```

Rules:

- Postfix `?` on an error-union expression propagates on error: on success it
  yields `T`, and on error it returns the error from the current function after
  running its `defer`s. The propagation point is visible at every call.
- `@is_error(x)` is a boolean compiler intrinsic for an error union. In the
  branch where it is true, `x` is narrowed to its error type — `error` for a
  universal error union, or the declared error enum for a narrow one; in the
  false branch `x` is narrowed to its success type `T`. The compiler enforces
  the narrowing, not a library type guard.
- `switch` over a declared error enum must be exhaustive because the set is
  closed (D-ERR-8). `switch` over the universal `error` type needs a catch-all
  arm because the set is open.
- No error is propagated, swallowed, or converted implicitly. In
  particular, an error-union value written as the last expression of a
  function body is not returned automatically (D-CTL-5): leaving it there
  to be discarded is a compile error, so write `return` in front of it,
  propagate with `?`, or handle it with `switch`.

**Open sub-questions.** Does `?` work inside `defer`? (Proposal: no; see
Q-ERR-1.)

### D-ERR-4 — Panics

**Accepted (user-ratified 2026-12-21, amended).** `panic("message")` represents an unrecoverable bug or broken invariant. A panic unwinds only to the enclosing task boundary, running active `defer` blocks in LIFO order (D-ERR-13), and is observed across `join()` as a `T | E` value carrying a panic tag (D-ERR-10). VA provides no `recover()`. Unwinding across `extern` FFI boundaries is strictly forbidden.

**Rules:**
- **Task-bounded unwinding (D-ERR-13):** `panic("message")` unwinds to the enclosing task boundary and runs active `defer` blocks in LIFO order.
- **Observation at `join()` (D-ERR-10 / D-ERR-13):** A panicked task's `join()` returns `T | E` populated with a dedicated panic error tag.
- **Top-level and unjoined termination:** A panic reaching the boundary of `main`, or occurring in an unjoined task, prints a diagnostic with a backtrace and exits the process with code `101`.
- **No `recover()`:** Panics cannot be caught or recovered as control flow; recoverable failures must use `T | E` error unions.
- **Freestanding targets:** Freestanding builds have no task boundary, so any panic terminates execution immediately.
- **FFI (`extern`) boundary barrier:** Unwinding across `extern` boundaries is strictly forbidden. Foreign `extern "C"` functions must not unwind into VA frames, and VA-exported `extern "C"` functions/callbacks install a hard panic-to-abort barrier (printing a diagnostic and exiting with code `101` rather than unwinding into foreign caller frames).
- **Unified trap semantics (D-CTL-8 / D-SAF-12):** Reaching `unreachable` (D-CTL-8) and failing runtime safety checks (bounds, integer overflow, division/modulo by zero, non-finite float traps per D-SAF-12) raise ordinary panics across all build modes.

**Why.** Two failure modes — recoverable errors and bugs — is the right number.
A catchable panic becomes an exception by another name. Task-bounded unwinding gives deterministic `defer` cleanup and prevents cross-ABI unwinding undefined behavior.

**Open sub-questions.** None; the `extern "c"` panic question is resolved by the FFI boundary barrier rule above.

### D-ERR-5 — Asserts

**Accepted (user-ratified 2026-12-21, amended — reconciled with D-SAF-11).** VA provides two assertion primitives — `assert` and `debug_assert` — aligned with D-SAF-11. `assert` remains active in all build modes (including `release-fast`), while `debug_assert` is stripped in `release-fast`. `assert_always` is removed.

| Form | Behavior |
| --- | --- |
| `assert(cond, "msg")` | Active in all build modes (`debug`, `release-safe`, `release-fast`). Raises an ordinary D-ERR-4 panic when `cond` is false. |
| `debug_assert(cond, "msg")` | Active in `debug` and `release-safe`; completely compiled out in `release-fast` (neither the check nor `cond` is evaluated). Raises an ordinary D-ERR-4 panic when active and `cond` is false. |

**Why.** Keeps `assert` as a checked operation that panics across all optimization levels, without forcing developers to remember a third `assert_always` variant for production invariants, while still giving `debug_assert` for expensive development-only checks. This does not by itself make safe code zero-UB: manual allocator ownership is a contract, safe VA code can still double free and use freed memory, and the no-UB promise is not yet met (decision 0081).

**Open sub-questions.** None.

## Diagnostics for errors

### D-ERR-6 — Error context

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Errors carry only a tag by default, with no payload and no
backtrace, because error values must be cheap to pass through error-union returns.
Richer context is opt-in:

```
return error.Context(FileError.FileNotFound, "config.va: no such file")
```

**Why.** Making every error carry a message allocates on the error path and
changes the ABI of every fallible function. Opt-in context keeps the fast path
fast and makes the expensive path visible.

**Open sub-questions.** Does `?` preserve context, or does it discard it?
(Proposal: preserve, but document that context allocation is visible at the
call site.)

### D-ERR-7 — Error unions and the `error` type

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).**

A function that can fail returns an error union, written `T | error`, or
`T | E` where `E` is a declared error enum (D-ERR-8) for a narrower failure
set:

```
fn read_config(path: str): Config | error { ... }
fn parse_int(s: str): i32 | ParseError { ... }
```

- `error` is a built-in first-class type: a universal error type analogous to
  Zig's `anyerror`. Any value of any `enum(error)` type is assignable to
  `error`; the reverse requires explicit narrowing (`@is_error(x)`, `switch`).
- `error` is usable anywhere a type is: variables `e: error`, parameters,
  struct fields, `[]error`, `?error`, and other type positions.
- `T | error` means "a `T`, or any error". `T | ParseError` means "a `T`, or one
  of the closed `ParseError` tags".
- The right side of an error union is either `error` or an `enum(error)` type.
  `T | E` is a built-in tagged union (tag plus storage for `T`), not a general
  TypeScript union; it does not open the door to unions of records
  (D-TYP-16, Q-TYP-12 closed).
- The union itself does not allocate. Opt-in error context is separate
  (D-ERR-6).
- Postfix `?` propagation and `@is_error(x)` narrowing work unchanged (D-ERR-3).
- `void | E` is the fallible form of a function that returns nothing on
  success. Bare `return`, `return void`, and falling off the end all
  return the `void` success value; only an explicit error return or `?`
  propagation returns an error (D-CTL-5).

**Why.** `T | error` replaces `!T` with the same `|` union syntax used by
D-TYP-16, and makes `error` an ordinary type that can appear anywhere a type
can. Keeping `T | ErrorEnum` as the narrow form preserves closed error sets
and exhaustive handling.

**Alternatives.** `!T` (superseded D-ERR-1) — rejected in favor of a
first-class error type. `[T, Error]` tuples and library `Result<T, E>` —
rejected as before. A single universal error type with no narrower form —
rejected: it loses closed-set exhaustiveness (D-ERR-8).

### D-ERR-8 — Error enums

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Error enums are declared with `enum(error)` and
remain closed:

```
enum(error) FileError {
    FileNotFound,
    PermissionDenied,
    OutOfMemory,
}
```

- Variants are error tags with no payload; error context stays opt-in and
  separate (D-ERR-6).
- An error enum is a first-class type. Its values are written
  `FileError.FileNotFound` and are assignable to `FileError` and to universal
  `error`.
- Ordinary `enum` declarations are not error types and do not take part in
  error unions, `?`, `@is_error(x)`, or error-set exhaustiveness.
- Error enums are closed: `switch` over one must be exhaustive (D-ERR-3), and
  a function returning `T | FileError` may only produce tags from `FileError`.
- The compiler may infer concrete tags inside a function for diagnostics and
  optimization, but the declared type of `T | error` is universal; the narrow
  contract is written `T | ErrorEnum`.

**Why.** `enum(error)` extends the existing enum declaration instead of
introducing a second declaration form, and error tags widen to the universal
`error` type. The closed error enum keeps exhaustive switching, the property
that made error sets worth having.

## Open questions

- **Q-ERR-1** (Closed 2026-12-20 by D-ERR-9) Does an error union allow `?` inside `defer`? (Proposal: no; a failing
  cleanup is a panic or a logged warning, not a propagated error.)
- **Q-ERR-2** (Closed 2026-12-19 by D-ERR-2; kept by D-ERR-8) Declared error
  enums are closed. A caller cannot add a tag to a callee's closed set; it can
  only union the callee's error enum into its own return type or widen it to
  universal `error`.
- **Q-ERR-3** (Closed 2026-12-20 by D-ERR-10; final 2026-12-21) How do errors cross threads? Error values cross by value with link-time resolved, process-unique opaque tag IDs and value-copied payloads under standard escape and race rules.
- **Q-ERR-4** (Closed 2026-12-20 by D-ERR-11) Is there a way to convert between an error union (`T | error`) and `?T`?
- **Q-ERR-5** (Closed 2026-12-20 by D-ERR-12) Do error tags have numeric values, for FFI and for stable wire
  formats? (Proposal: explicit integer-backed error enums.)

## Cross-references

- `defer` and `errdefer` are specified in [04 Control flow](04-control-flow.md).
- Panic output and exit codes: [17 Runtime](17-runtime.md).
- Error handling in `extern` code: [11 Systems access](11-systems-access.md).
- How `T | error` is lowered: [12 Compilation](12-compilation.md).
