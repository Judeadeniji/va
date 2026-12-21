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
f = fs.open(path)?          // propagate on error; yields the file

result = fs.open(path)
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
- No error is propagated, swallowed, or converted implicitly.

**Open sub-questions.** Does `?` work inside `defer`? (Proposal: no; see
Q-ERR-1.)

### D-ERR-4 — Panics

**Proposed (2026-12-20).** `panic("message")` unwinds only to the enclosing
task boundary, running `defer` blocks in LIFO order (D-ERR-13). A panicked
task's `join()` returns `T | E` with a panic tag. A panic in the main task, or
in a task nobody joins, prints a backtrace and exits with code 101. There is
no `recover()`. Freestanding targets have no task boundary, so a panic
terminates. Unwinding across `extern` calls is not allowed. `unreachable` and
failed safety checks are ordinary panics.

**Why.** Two failure modes — recoverable errors and bugs — is the right number.
A catchable panic becomes an exception by another name.

**Amended 2026-12-20 to match D-CTL-8.**
**Amended 2026-12-21: see D-ERR-13.**

**Open sub-questions.** Are panics allowed in `extern "c"` functions?
(Proposal: no; unwinding across `extern` calls is not allowed, per D-ERR-13.)

### D-ERR-5 — Asserts

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `assert(cond, "msg")` panics when false, compiled out in `--release-fast`; `assert_always(cond, "msg")` panics when false, never compiled out; `debug_assert(cond, "msg")` is an alias for `assert`.

| Form | Behavior |
| --- | --- |
| `assert(cond, "msg")` | Panics when false. Compiled out in `--release-fast`. |
| `assert_always(cond, "msg")` | Panics when false. Never compiled out. |
| `debug_assert(cond, "msg")` | Alias for `assert`. |

**Why.** The distinction between "this should never happen, but if it does I
want to know in production" and "this is a development check" is real, and one
keyword cannot express both.

**Open sub-questions.** Resolved (2026-12-20): yes, `unreachable` is a
statement. It resolves to the `never` type and is not undefined behavior if
reached; it marks code that cannot be executed. This amends Q-CTL-4 and D-SAF-3.

## Diagnostics for errors

### D-ERR-6 — Error context

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Errors carry only a tag by default, with no payload and no
backtrace, because error values must be cheap to pass through error-union returns.
Richer context is opt-in:

```
return error.Context(FileError.FileNotFound, "config.nyx: no such file")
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
- **Q-ERR-3** (Closed 2026-12-20 by D-ERR-10) How do errors cross threads? (Proposal: error tags are plain
  integers and cross freely; context must be explicitly sent.)
- **Q-ERR-4** (Closed 2026-12-20 by D-ERR-11) Is there a way to convert between an error union (`T | error`) and `?T`?
- **Q-ERR-5** (Closed 2026-12-20 by D-ERR-12) Do error tags have numeric values, for FFI and for stable wire
  formats? (Proposal: explicit integer-backed error enums.)

## Cross-references

- `defer` and `errdefer` are specified in [04 Control flow](04-control-flow.md).
- Panic output and exit codes: [17 Runtime](17-runtime.md).
- Error handling in `extern` code: [11 Systems access](11-systems-access.md).
- How `T | error` is lowered: [12 Compilation](12-compilation.md).
