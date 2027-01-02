# Diagnostics

Every error has a stable code, points at the exact source span, says what is
wrong in plain language, and usually says what to write instead. This chapter
shows the anatomy, the errors you will actually meet, the machine-readable
form, and the line between diagnostics (compile time) and panics (run time).

## Anatomy of a diagnostic

Write `let`, which VA does not have:

```va-fragment
fn main(): i32 {
    let x = 1
    return x
}
```

```text
error[E0115]: `let` is not VA syntax. Write `const x = 42` for a value that never changes, or `var x = 42` if it changes
  --> d.va:2:5
  |
2 |     let x = 1
  |     ^^^
```

Every part earns its place:

| Part | Here | Meaning |
| --- | --- | --- |
| Severity | `error` | `error`, `warning`, or a lint. Errors stop compilation. |
| Code | `E0115` | Stable identifier. Searchable, linkable, never reused. |
| Summary | `` `let` is not VA syntax. Write ... `` | What is wrong and what to write instead, in one or two sentences. |
| Location | `d.va:2:5` | File, 1-based line, 1-based column. |
| Snippet | `2 \|     let x = 1` | The source line, with its line number. |
| Caret span | `^^^` | Exactly the offending characters, no more. |

Codes are grouped by area: `E01xx` syntax, `E02xx` names and modules,
`E03xx` types, `E04xx` safety rules such as `unsafe` requirements, `E05xx`
flow and escape analysis. Warnings use `W` codes and lints `L` codes.
`va explain CODE` prints the long explanation for any of them (below).

An unknown import blames the quoted path string, not the name it is
assigned to, in the terminal and in the editor alike:

```text
error[E0202]: unknown import "nosuchpkg" from casc.va: no such file, manifest dependency, [alias] target, or stdlib package. Check the path, or declare it in va.toml
  --> casc.va:1:21
  |
1 | const pkg = @import("nosuchpkg")
  |                     ^^^^^^^^^^^
```

One unknown import names its fix directly: `@import("heap")` (and the
path guess `@import("mem/heap")`) reports that there is no standard
library package `heap` and that the allocators live under `mem`, so
import `mem` and write `mem.heap.gpa()`, `mem.heap.fixed(buf)`, and
so on. The flat guesses `mem.gpa()` and `mem.Gpa` get the same
pointer to `mem.heap`. A user package or dependency of your own named
`heap` is fine: the name is free, and only an unresolved `heap`
import gets this diagnostic.

Notice what did not happen: the code that used the missing module did not
produce a second, cascading error. First error first, no cascades, is a
design rule. When the compiler reports several errors, they are independent
problems, in source order, and fixing the first one is always a reasonable
move. The one exception to be aware of is raw syntax damage, where the
parser may report a few follow-on errors while it resynchronizes; even then,
fix the first and re-run before reading the rest.

Names get suggestions when a close spelling exists:

```text
error[E0200]: `cont` is not defined here. Did you mean `count`?
  --> typo.va:3:12
  |
3 |     return cont
  |            ^^^^
```

## The errors you will meet first

Each example is the real output of `va check` on the fragment shown. Read the summary first; it usually contains the fix.

### Semicolons do not exist: E0101

```va-fragment
fn main(): i32 {
    const x = 1;
    return x
}
```

```text
error[E0101]: semicolons are not used in VA. End each statement with a newline instead
  --> d.va:2:16
  |
2 |     const x = 1;
  |                ^
```

Statements end at newlines. A line continues only when it is syntactically
incomplete, for example inside unclosed brackets or after a binary operator.

### Assigning to something undeclared: E0307

```va-fragment
fn main(): i32 {
    x = 1
    return 0
}
```

```text
error[E0307]: `x` has not been declared. Write `const x = ...` for a value that never changes, or `var x = ...` if it changes
  --> d.va:2:5
  |
2 |     x = 1
  |     ^
```

Bare assignment never declares. Every binding carries its keyword: `const`
for a value that never changes, `var` for one that does, `comptime const`
for a compile-time constant.

### Reassigning a const: E0307

```va-fragment
fn main(): i32 {
    const x = 1
    x = 2
    return x
}
```

```text
error[E0307]: cannot assign to `x` because it was declared with `const`. Declare it as `var x = ...` if it needs to change
  --> d.va:3:5
  |
3 |     x = 2
  |     ^^^^^
```

Same code, different summary: the code names the family (you cannot assign
to this), the summary names your exact case.

### Unknown name: E0200

```va-fragment
fn main(): i32 {
    return missing_name
}
```

```text
error[E0200]: `missing_name` is not defined here. Check the spelling, or declare it before this point
  --> d.va:2:12
  |
2 |     return missing_name
  |            ^^^^^^^^^^^^
```

### Type mismatch: E0300

```va-fragment
fn main(): i32 {
    const x: i32 = "hello"
    return x
}
```

```text
error[E0300]: binding: expected i32, found str. These are different types and VA does not convert between them automatically
  --> d.va:2:20
  |
2 |     const x: i32 = "hello"
  |                    ^^^^^^^
```

VA never converts between types implicitly, not even between integer widths.
Convert explicitly, for example `i64(x)`, or with `@int_cast(x)` when the
conversion can fail at run time (appendix B).

### A frame value escaping: E0510

```va-fragment
fn bad(): []i32 {
    var xs = [1, 2, 3]
    return xs[0..2]
}
```

```text
error[E0510]: `xs` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
  --> d.va:3:5
  |
3 |     return xs[0..2]
  |     ^^^^^^^^^^^^^^^
```

Slices and pointers into the current frame must not outlive the call. The
compiler proves this statically; there is no borrow checker syntax to learn,
and no dangling slice at run time.

### A must-consume handle dropped: E0501

```va-fragment
const thread = @import("thread")

fn work(): i32 {
    return 42
}

fn main(): i32 {
    const h = thread.spawn(work)
    return 0
}
```

```text
error[E0501]: `h` is never finished on the exit path. Finish this thread.JoinHandle(i32) exactly once using one of: `join(self: thread.JoinHandle(T)): T | thread.PanicError`; `detach(self: thread.JoinHandle(T)): void`, or transfer it to the caller by returning it
  --> d.va:9:5
  |
9 |     return 0
  |     ^^^^^^^^
```

A `JoinHandle` must be joined or detached exactly once on every path.
Discarding it with `_ =` is rejected too. The same rule covers
`OwnedBackdrop` and `CancelSource` and their `close()` methods.

### Non-exhaustive switch: E0316

```va-fragment
enum Color { Red, Green, Blue }

fn code(c: Color): i32 {
    return switch c {
        case Color.Red { 1 }
        case Color.Green { 2 }
    }
}
```

```text
error[E0316]: non-exhaustive switch over Color: missing Blue
  --> d.va:4:12
  |
4 |     return switch c {
  |            ^^^^^^^^^^
```

The diagnostic names the missing case. Add it, or add an `else` arm when a
catch-all is really what you mean.

### Missing return: E0314

```va-fragment
fn f(x: i32): i32 {
    if x > 0 {
        return x
    }
}
```

```text
error[E0314]: `f` can finish without returning a value of type i32. Add `return ...` on every path that reaches the end.
  --> d.va:1:4
  |
1 | fn f(x: i32): i32 {
  |    ^
```

Function bodies never return their last expression implicitly. Every path
through a value-returning function ends in an explicit `return`.

## va explain

Every code has a long explanation, available offline from the binary:

```text
$ va explain E0307
E0307
E0307: You cannot assign to this. Only `var` bindings, fields of mutable values, and elements of mutable slices can be assigned to.
```

Warnings and lints explain the same way (`va explain W0001`). An unknown
code exits 1: `va explain E9999` prints
`error: unknown diagnostic code E9999` and nothing else. Codes are never
renumbered or reused, so a code you learn today means the same thing in the
next release, and a code in a search result or an old log stays meaningful.

## Machine-readable diagnostics

`--message-format=json` (or `--json`) emits one JSON object per diagnostic,
schema version 1, with exact spans. Editors, CI annotators, and coding
agents should consume this instead of scraping the human format:

```text
$ va check --message-format=json d.va
{"schema":1,"severity":"error","code":"E0200","message":"`missing_name` is not defined here. Check the spelling, or declare it before this point","spans":[{"file":"d.va","is_primary":true,"start":28,"end":40,"line":2,"column":12,"end_line":2,"end_column":24,"label":null}],"children":[]}
```

The fields:

| Field | Meaning |
| --- | --- |
| `schema` | Schema version, currently `1`. |
| `severity` | `error` or `warning`. |
| `code` | The diagnostic code, for example `E0200`. |
| `message` | The summary text, same as the human format. |
| `spans` | List of spans. Each has `file`, `is_primary`, UTF-8 byte offsets `start` and `end` (half-open), and 1-based `line`, `column`, `end_line`, `end_column`, plus a `label` that may be `null`. |
| `children` | Related notes and help items; empty when there are none. |

Zero-span diagnostics emit `"spans":[]`. JSON never contains ANSI color
escapes, even with `--color=always`. Diagnostics are ordered deterministically
by file and position, so output is stable across runs and diffable in tests.

## Error limits

By default the compiler stops after 20 errors, because the twenty-first is
usually a cascade of the first twenty. `--error-limit N` changes the cap and
`--error-limit=0` means unlimited, which is what editors and agents collecting
a full pass should use. When the limit cuts output short, the compiler says
so:

```text
$ va check --error-limit 2 many.va
error[E0200]: `missing0` is not defined here. Check the spelling, or declare it before this point
  --> many.va:2:16
  |
2 |     const a0 = missing0
  |                ^^^^^^^^
error[E0200]: `missing1` is not defined here. Check the spelling, or declare it before this point
  --> many.va:3:16
  |
3 |     const a1 = missing1
  |                ^^^^^^^^
error: aborting due to 5 errors; pass --error-limit=0 to show all
```

Warnings do not count toward the limit unless promoted to errors.

## Warnings and warning policy

Some findings are errors by default, because the code almost certainly
does not do what was meant: an unused variable, import, parameter, or
private declaration (`W0001`), unreachable code (`E0503`, in every build
mode), a value overwritten before it is read (`W0004`), a condition that
is always true or false or already settled by an earlier null check
(`W0005`), assigning a variable to itself (`W0009`), a cast to the type
the value already has (`W0012`), comparing a value with itself (`W0013`),
and a repeated pure condition operand such as `x > 0 && x > 0`
(`W0014`). Compilation stops until the code is fixed, or the finding is
suppressed as described below.

Unused import, `W0001`:

```text
error[W0001]: unused import `fmt`
  --> unimp.va:1:7
  |
1 | const fmt = @import("fmt")
  |       ^^^
```

Unreachable code, `E0503`, for statements after a `return`, `break`,
`continue`, `panic(...)`, a call to a `never` function, or any other
expression that never falls through. The editor greys the dead region
out and offers to remove it:

```text
error[E0503]: unreachable code: this can never run
  --> p.va:4:13
  |
4 |     var x = 1
  |             ^
  --> p.va:3:5
  = note: the expression above never returns, so nothing after it in this block runs
```

Code after a conditional `panic` or an `assert` is reachable and is not
flagged. A redundant cast such as `i64(x)` where `x` is already an `i64`
is an error too. A cast that pins a literal (`i32(5)`), truncates
(`u8(300)`), widens or narrows, changes slice constness, or converts
between an enum and its backing type is a real conversion and is not
flagged, and neither is a cast inside a generic function, where it may
convert for another instantiation. The editor greys a redundant cast
out and offers to remove it, keeping the value as written. Comparing a
value with itself is an error, with one exemption: `x != x` is the NaN
test and stays quiet, while `x == x` is flagged. A repeated condition
operand is only flagged when evaluating it again cannot change
anything, so `check() && check()` is not flagged. Named constants are
exempt from the constant-condition error, so a feature flag written as
`comptime const feature = true` stays quiet, and target checks such as
`builtin.os == .linux` are never flagged.

The remaining findings are warnings: they compile and exit 0. Using a
deprecated declaration, `W0002` (declared with
`#[deprecated("use new_fn instead")]` on the function):

```text
warning[W0002]: `old_fn` is deprecated: use new_fn instead. It still works, but new code should not use it
  --> dep.va:6:12
  |
6 |     return old_fn() - 1
  |            ^^^^^^
```

The other warning families are a binding shadowing an outer name
(`W0006`), identical branches (`W0007`), a switch arm an earlier range
already covers (`W0008`), a loop whose body cannot change its condition
or leave it (`W0010`), `defer` inside a loop, which registers one more
deferred call per iteration (`W0011`), an operation that does nothing
such as `x * 1`, `x == true`, or `!!x` (`W0015`), a pure value computed
and discarded, including a call like `math.sqrt(x)` whose result is
thrown away (`W0016`), comparing floats for exact equality (`W0017`),
an empty `if`, `else`, loop, or switch arm block (`W0018`), a bare
`return` as the last statement of a function that returns nothing,
or of a function returning success or an error, where falling off
the end already returns success (`W0019`), an `else` after a branch
that always leaves (`W0020`), an
`if` whose only statement is another `if` (`W0021`), a `var` that is
never changed (`W0022`), a type annotation that only repeats the
initializer (`W0023`), a `pub` that nothing outside can use, such as
`pub` on a declaration inside a function or on a test (`W0024`), an
`unsafe` block with nothing in it that needs `unsafe`, or one already
inside an `unsafe` block (`W0025`), and an import inside a function or
block instead of at the top of the file (`W0026`).

A few exemptions keep these honest. Adding 0 is only flagged for a known
integer, because float `-0.0 + 0` is `+0.0`, so `x + 0` on a float is a
real operation. Comparing a float against exact `0.0` is not flagged,
neither is the `x != x` NaN test, and exact float comparisons inside
`test` blocks stay quiet because tests assert exact values. An annotation that pins a width,
such as `x: i64 = 5`, is not redundant. A `var` whose fields or elements
are assigned, whose address is taken, or that is used as a method
receiver counts as changed. An empty loop whose condition does the work
through a call, such as `while next() { }`, is not flagged.

Every finding belongs to a named family, and each family has a
level. `allow` silences it, `warn` reports a warning, `deny` reports
an error, and `forbid` reports an error that a local
`#[allow(...)]` cannot lower. The defaults are:

| Family | Code | Default |
| :--- | :--- | :--- |
| `unused` | `W0001` | deny |
| `deprecated` | `W0002` | warn |
| `legacy_method` | `W0003` | warn |
| `dead_store` | `W0004` | deny |
| `constant_condition` | `W0005` | deny |
| `shadow` | `W0006` | warn |
| `identical_branches` | `W0007` | warn |
| `unreachable_arm` | `W0008` | warn |
| `self_assignment` | `W0009` | deny |
| `loop_progress` | `W0010` | warn |
| `defer_in_loop` | `W0011` | warn |
| `redundant_cast` | `W0012` | deny |
| `self_comparison` | `W0013` | deny |
| `duplicate_condition` | `W0014` | deny |
| `identity_operation` | `W0015` | warn |
| `discarded_result` | `W0016` | warn |
| `float_equality` | `W0017` | warn |
| `empty_block` | `W0018` | warn |
| `needless_return` | `W0019` | warn |
| `redundant_else` | `W0020` | warn |
| `collapsible_if` | `W0021` | warn |
| `needless_var` | `W0022` | warn |
| `redundant_annotation` | `W0023` | warn |
| `redundant_pub` | `W0024` | warn |
| `unnecessary_unsafe` | `W0025` | warn |
| `inline_import` | `W0026` | warn |
| `naming` | `W0027` | allow (opt-in) |
| `unused_allow` | `W0028` | warn |
| `unreachable` | `E0503` | deny |

Inside a `test` block a deny is capped at a warning, so a test can
hold a deliberately unused binding or a constant condition without
failing the build; `forbid` is not capped. Exact float comparisons
inside tests stay quiet entirely.

A package sets levels in `va.toml`, and the editor reads the same
section live, so editing it re-levels diagnostics without saving:

```toml
[lint]
naming = "warn"
unused = "deny"
shadow = "forbid"
```

Entries apply in the order written. The group name `lint` sets every
family at once, so `lint = "allow"` followed by `shadow = "warn"`
leaves only shadowing on, while the same lines in the other order
silence everything. An unknown family name or level in `[lint]` is
an error naming the known families.

Command-line flags override the manifest, in the order given:
`-Wnaming` warns, `-Wno-unused` allows, `-Wdeny-shadow` and
`-Wforbid-shadow` error, and `-Werror` promotes every remaining
warning to an error. That last one is the CI setting. An unknown
family in a `-W` flag is a usage error. Flags apply to dependencies
too; the manifest section applies only to its own package.

For a single declaration, `#[allow(unused)]` above it suppresses that
family inside it, and one attribute can name several families:
`#[allow(unused, shadow)]`. An allow cannot lower a `forbid` family:
writing one is an error, and the diagnostic still reports. An allow
that names a family that does not exist is also an error (`E0323`),
because it would suppress nothing. And an allow that suppresses
nothing, including one for a family the package already allows,
warns as `unused_allow` (`W0028`) so stale allows do not accumulate
and hide future warnings.

Naming conventions (`W0027`) are opt-in only. Nothing is checked
until a package writes `naming = "warn"` (or `"deny"`) under `[lint]`
in `va.toml`, or a single run passes `-Wnaming`. When on, the rules
are: `snake_case` for functions, variables, parameters, captures, and
fields; `CamelCase` for types, variants, and type functions; and
`SCREAMING_SNAKE_CASE` for `const` and `comptime const` bindings.
Exempt: `extern` declarations and their parameters, fields of a
`#[c]` struct, imports, re-exports that keep the target's name such
as `pub const List = list.List`, type-valued constants such as
`const Bytes = List(u8)`, and any name starting with `_`. There are
no documentation, complexity, import-order, or line-length lints;
the formatter owns layout, and the rest is left to review.

Some diagnostics carry a mechanical fix that cannot change what the
program does: removing a redundant cast, a self-assignment, an
identity operation, a discarded pure expression, a needless
`return`, a redundant annotation, an unnecessary `unsafe`, or an
unused `#[allow(...)]`, and changing a never-changed `var` to
`const`. The editor also offers fixes that need the surrounding
text, such as moving an inline import to the top of the file and
dropping a redundant `else`. `va check --fix` applies those in place and
reports what remains, the editor offers the same edit as a quick
fix, and `va check --lint --json` prints one JSON object per diagnostic with
its `lint` family and `fix` payload for tools.

## Panics are not diagnostics

A diagnostic is a compile-time rejection: no program ran, exit code 1. A
panic is a run-time failure in a program that compiled: explicit `panic(...)`,
integer overflow (checked in every build mode), an out-of-bounds index,
unwrapping a
null optional. Panics exit with code 101 and print the message, the source
location, and a backtrace:

```va
fn boom(): i32 {
    panic("something broke")
}

fn main(): i32 {
    return boom()
}
```

```text
$ va run pan.va
thread 0 panicked: something broke at pan.va:2:5

stack backtrace:
   0: boom
   1: main
```

Checked arithmetic panics the same way, with the operation named:

```text
thread 0 panicked: integer overflow at ovf.va:3:12

stack backtrace:
   0: main
```

In a release build the backtrace names the panicking function, every ancestor that can panic in
its own body, and `main`; a frame that only forwards a call to another function may be left out.
A debug build names every frame.

Set `VA_BACKTRACE=0` to suppress the backtrace when only the message matters,
for example in test output. `VA_BACKTRACE=1` and `VA_BACKTRACE=full` show it;
showing it is also the default. A panic in one test fails that test without
hiding the others (chapter 14), and a panic in a spawned thread is delivered
to the joiner as an error value instead of taking the process down.

Errors you expect belong in error unions, not panics. A panic means a bug:
an invariant broke. If a caller can reasonably recover, return `T | E` and
let them decide.

## Common errors

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `` `let` is not VA syntax `` (E0115) | Habit from Rust or JavaScript. | `const` if it never changes, `var` if it does. |
| `semicolons are not used in VA` (E0101) | Habit from C-like languages. | Delete the semicolon; end the statement with a newline. |
| `` `x` has not been declared `` (E0307) | Bare assignment used as declaration. | Declare with `const` or `var` first. |
| `cannot assign to ... declared with const` (E0307) | Mutating an immutable binding. | Change the declaration to `var`, or shadow in a nested scope. |
| `` `name` is not defined here `` (E0200) | Typo, or use before declaration. | Check the spelling (read the suggestion), declare it earlier. |
| `expected i32, found str` (E0300) | Wrong type, or a missing conversion. | Fix the value, or convert explicitly with `T(x)` or `@int_cast(x)`. |
| `points into the current function call` (E0510) | Returning a slice or pointer into the frame. | Return a copy, or allocate with an allocator that outlives the call. |
| `never finished on the exit path` (E0501) | Dropped must-consume handle: `JoinHandle`, `OwnedBackdrop`, `CancelSource`, or a user type declared with `#[must_consume(using = [...])]`. | Finish it exactly once on every path with one of the finisher signatures the error lists (`join()` or `detach()` for a `JoinHandle`, `close()` for a backdrop handle), or transfer it by returning it. |
| `` `missing` cannot finish a `Conn` value `` (E0521) | A finisher listed in `#[must_consume(using = [...])]` does not exist as a method on that type in its defining module, or is a field or a free function without a receiver. | Define the finisher with the type, or list a method that exists (chapter 8). |
| `` `close` cannot finish a `Conn` value: its receiver is ... `` (E0522) | A listed finisher has the wrong receiver, no receiver, or only exists for one specialization of a generic type. | Give it a `self: T` or `self: *T` receiver, for every instantiation of a generic type. |
| `` #[must_consume] on `Conn` must be written as ... `` (E0520) | The declaration is malformed: no `using` list, an empty list, or a duplicate name. | Write `#[must_consume(using = [close])]` with at least one finisher, each name once. |
| `` #[must_consume] cannot be declared on type alias ... `` (E0523) | The attribute is on an alias, a plain function, a binding, or an error enum. | Declare it on the struct, enum, or type function returning one, where the type is defined. |
| `` `collections.List(?fs.File)` is not supported yet `` (E0517) | A container form teardown cannot finish: a handle retained in an optional or error union, an unannotated aggregate containing a handle, a handle under a slice, a must-consume map key, a handle in fixed storage, a handle payload copied out on read, or a copy-out operation on an admitted element. Owning containers, mutex and rwlock payloads, and channels admit a must-consume element itself, nested owning containers included, and finish it recursively at teardown. | Store the handle itself as the element, annotate the aggregate with a finisher that finishes the handle, use a plain map key, build an owning container instead of fixed storage, borrow the element place with `at`, `with`, or `write`, or remove the element with `pop`, `remove_at`, `take`, or `replace` to take ownership (chapters 11 and 12). |
| `cannot move to another thread` or `cannot be kept in` (E0518) | An `fs.File`, stream, or `process.Child` returned from a child, captured by parallel workers, kept under a slice or pointer, or retained in an optional, error union, heap slice, or pointer; or a spawned function value whose captures are not visible. Container, payload, and channel storage is admitted and finished at teardown. | Pass or capture the handle into `thread.spawn` instead, keep it in a named binding, extract fallible results immediately with `?` or `switch`, and finish it explicitly (chapter 12). |
| `cannot move here because an allocator view` (E0519) | Moving a `Fixed`, `Arena`, `DebugAllocator`, or `FailingAllocator` owner after `owner.allocator()` took a view that points at its binding. | Finish the owner where it stands with `unsafe { owner.deinit() }` after the view's last use, or move the owner before taking the view (chapters 8 and 11). |
| `a backdrop.Backdrop view is frame-bound` (E0511) | Returning, storing, sending, or capturing a `Backdrop` view. | Keep the view in its frame and pass it down, or store an `OwnedBackdrop` and derive the view where it is used (chapter 12). |
| `non-exhaustive switch` (E0316) | A case is missing. | Add the named case, or an `else` arm. |
| `can finish without returning` (E0314) | A path falls off the end. | Add `return ...` on every path. |
| `unknown intrinsic` (E0318) | Invented or misspelled `@name`. | The intrinsic set is closed; see appendix B. |
| `requires an unsafe block` (E0400) | Raw pointer or unchecked operation in safe code. | Wrap the smallest possible region in `unsafe { ... }`, or use the checked operation. |
| `unused import` (W0001) | Import left behind after a refactor. | Remove it, or rename with a leading underscore if intentional. |
| Exit 101 with `integer overflow` | Checked arithmetic overflowed. | Widen the type, check the range, or use `@truncate` if wrapping is intended. |

## A note on message design

Diagnostic messages never cite internal design documents or decision
identifiers. The design docs guide the compiler; they are not homework for
the person reading an error at 2 a.m. A message names the problem, shows the
span, and states the fix in terms of the code in front of you. If a message
ever fails that test, that is a compiler bug worth reporting, with the code
(`E0307` and friends) attached so it can be found again.
