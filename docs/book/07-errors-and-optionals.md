# Errors and optionals

Programs fail in two different ways. Sometimes failure is expected: the input is empty, the file is missing, the number is too big. The caller can do something about it, so the failure is data and travels through return values. Sometimes failure means the program itself is broken: an invariant does not hold, an index is out of bounds, a value that must exist does not. That is a panic, and it stops the program.

VA keeps those two apart. There are no exceptions, and there is no `try`/`catch`. A function that can fail says so in its return type, the caller decides what to do at each call site, and every exit path is visible in the source. This chapter covers error unions, propagation, cleanup with `errdefer`, panics, general unions, and optionals. Structs and enums are in [Structs, enums, and methods](06-structs-enums-methods.md); the memory behind slices and pointers is in [Memory](08-memory.md).

Examples either print their result or return it as the process exit code. When a program returns `42`, that is the answer to check. Later fragments build on definitions from earlier examples in the same section, except fragments that show imports or a `main`, which are copyable as shown apart from companion files the prose names.

## Errors are values

A function that can fail returns an error union, written `T | E`: either a `T`, or an error from the error enum `E`. Error enums are declared with `enum(error)`:

```va
const fmt = @import("fmt")
const io = @import("io")

enum(error) ParseError { Empty, TooBig }

fn parse(n: i32): i32 | ParseError {
    if n == 0 { return ParseError.Empty }
    if n > 100 { return ParseError.TooBig }
    return n * 2
}

fn main(): void | io.IoError {
    const v = parse(21)
    if @is_error(v) {
        fmt.println("parse failed", [])?
        return
    }
    fmt.println("parsed {}", [v])?
    return
}
```

Output:

```text
parsed 42
```

Three things to notice. `return ParseError.Empty` returns an error and `return n * 2` returns the success value; both fit the declared type `i32 | ParseError`, and nothing is thrown. `@is_error(v)` asks which side of the union `v` is on, and where it is false, `v` is narrowed to `i32`, so printing it needs no cast. And `main` itself returns `void | io.IoError`, because printing can fail; the postfix `?` after each `fmt.println` propagates that failure out of `main`. Narrowing and propagation get their own sections below.

An error enum is a closed set of tags. `ParseError` has exactly two variants, they carry no payload, and a function returning `i32 | ParseError` can only ever produce those two. Closed sets make exhaustive handling possible: the compiler knows every error you might receive and tells you when you forgot one.

Only an `enum(error)` takes part in this machinery. An ordinary `enum` in a union is just a general union member (see the unions section below), and `@is_error` rejects it: a fragment returning `i32 | Color` for an ordinary `enum Color` fails with `error[E0318]: @is_error on non-error-union type (i32 | Color)`.

There is also a universal error type, spelled `error`. Any error enum value is assignable to `error`, and `T | error` means "a `T`, or any error at all". Prefer a named error enum in your own APIs, because it documents the failure set and keeps handling exhaustive. Reach for `error` when a function genuinely forwards failures from many unrelated places, accepting that callers then know only that something failed, not what.

## Checking and narrowing with `@is_error`

`@is_error(x)` is a compiler intrinsic, listed with the others in [Appendix B: Intrinsics](appendix-b-intrinsics.md). It takes an error union and returns a `bool`, and the compiler narrows the type of `x` in each branch: where it is true, `x` has the error type; where it is false, `x` has the success type. That narrowing is what lets the first example print `v` without a cast, and what lets you return a checked value directly:

```va
enum(error) ParseError { Empty, TooBig }

fn parse(n: i32): i32 | ParseError {
    if n == 0 { return ParseError.Empty }
    if n > 100 { return ParseError.TooBig }
    return n * 2
}

fn main(): i32 {
    const v = parse(21)
    if @is_error(v) { return 1 }
    return v
}
```

This program exits with code 42. After the `if`, the only way to reach `return v` is the success path, so `v` is an `i32` there. An `else` branch narrows the same way when you write one. Passing a plain non-union value to `@is_error` is an error (`error[E0318]: @is_error on non-error-union type i32`), not `false`.

Any branch that cannot fall through proves the other side, not just `return`: `panic("bad")`, `unreachable`, `break`, and `continue` all narrow the code after the `if`, including through an `else if` chain. `assert(condition, "message")` narrows too, because past the assert the condition holds, so `assert(!@is_error(v), "present")` makes `v` an `i32` for the rest of the block. `debug_assert` deliberately does not narrow, since it may be compiled out and then nothing was proved. A redundant check after narrowing is allowed: `assert(!@is_error(v), "present")` followed by a defensive `if @is_error(v) { return 1 }` compiles, and the same holds for a repeated null check, because the place was declared as an error union or optional even though its narrowed type no longer is one.

Because the error set is closed, `switch` over a narrowed error value must cover every variant:

```va
enum(error) ParseError { Empty, TooBig }

fn parse(n: i32): i32 | ParseError {
    if n == 0 { return ParseError.Empty }
    if n > 100 { return ParseError.TooBig }
    return n
}

fn code(n: i32): i32 {
    const v = parse(n)
    if @is_error(v) {
        return switch v {
            case ParseError.Empty { 10 }
            case ParseError.TooBig { 20 }
        }
    }
    return v
}

fn main(): i32 {
    return code(0) + code(200) + code(12)
}
```

This program exits with code 42: 10 for the empty input, 20 for the oversized one, and 12 for the value that parsed. Add a third variant to `ParseError` and this `switch` stops compiling until you handle it. That is the point of a closed set. A fragment with a missing case gets:

```va-fragment
fn f(e: ParseError): i32 {
    return switch e {
        case ParseError.Empty { 1 }
    }
}
```

```text
error[E0316]: non-exhaustive switch over ParseError: missing TooBig
```

An `else` arm is allowed when you truly want one answer for every remaining error, but writing the cases out is usually better: a new variant then forces a decision instead of silently joining the `else` bucket.

## Propagating with `?`

Checking every call by hand gets old fast. When the right response to a failure is "give up and let my caller decide", postfix `?` propagates: on success it yields the value, on error it returns the error from the current function immediately, running any deferred cleanup on the way out. This fragment builds on `parse` above:

```va-fragment
fn double_parsed(n: i32): i32 | ParseError {
    const v = parse(n)?
    return v + 1
}
```

If `parse` fails, the `?` returns that error from `double_parsed` at once; the `v + 1` line never runs. The propagation point is still visible at the call site, which is the difference from exceptions: you can see exactly which calls can make the function return early.

Propagation has one requirement: the enclosing function must return an error union that can carry the callee's error. Both of these fragments break that rule. First, an enclosing function with no error union at all:

```va-fragment
fn g(): i32 {
    return parse(0)?
}
```

```text
error[E0311]: postfix `?` requires the enclosing function to return an error union T | E
```

Second, an enclosing function whose error set does not include the callee's error:

```va-fragment
enum(error) A { X }
enum(error) B { Y }

fn fa(): i32 | A { return A.X }

fn g(): i32 | B {
    return fa()?
}
```

```text
error[E0311]: propagated error set is not contained in the enclosing function's error set
```

No error is converted implicitly. If `g` wants to translate `A.X` into `B.Y`, it has to check with `@is_error` and return the new error itself. That explicitness is deliberate: error translation is a design decision, and the code should show it. For the same reason, `?` on a value that cannot be an error is rejected with `error[E0311]: postfix \`?\` on non-error-union type i32`.

When a function forwards failures from two different error enums, its return type merges both sets with `|`. This fragment shows the shape:

```va-fragment
enum(error) A { X }
enum(error) B { Y }

fn fa(n: i32): i32 | A {
    if n == 1 { return A.X }
    return n
}

fn fb(n: i32): i32 | B {
    if n == 2 { return B.Y }
    return n
}

fn both(n: i32): i32 | A | B {
    const a = fa(n)?
    return fb(a)?
}
```

Here `both(42)` succeeds with 42, while `both(1)` or `both(2)` returns the corresponding error to the caller. Merging is how error sets grow as calls nest, while staying closed and named at every level.

> Status note: at the time of writing, `switch` over a narrowed merged error set such as `A | B` does not compile cleanly, even when every variant is listed: the compiler asks for an `else` arm (``error[E0316]: this switch needs an `else` arm to cover errors it does not name``), and adding one then fails during code generation. Handle merged errors with `@is_error` for now, or translate them into one error enum of your own before switching. Switching over the whole `i32 | A | B` value by member type, as in the general unions section below, does work.

## Functions that return only success or failure

A function with nothing to return on success uses `void | E`. Bare `return`, and falling off the end, both mean success; only an explicit error return or a propagated `?` means failure:

```va-fragment
enum(error) E { Bad }

fn validate(n: i32): void | E {
    if n == 0 { return E.Bad }
    return
}

fn run_it(n: i32): void | E {
    validate(n)?
    return
}
```

Here `run_it(1)` succeeds and `run_it(0)` returns `E.Bad`; a caller checks either with `@is_error`, exactly as with a payload-carrying union.

`main` may return `void`, an integer exit code, or `void | E`. The last form is the natural one for programs that print or do I/O, as in the first example of this chapter: propagate with `?`, and let the runtime report a failure that reaches the top. A `main` that returns an error, such as `return E.Bad` from `fn main(): void | E`, prints `error: main returned an error` and exits with code 1.

That message is deliberately plain. If your users deserve a better explanation, handle the error in `main` yourself, print what happened, and return a nonzero exit code.

## Cleanup: `defer` and `errdefer`

`defer` registers cleanup that runs when the enclosing scope exits, on every path: success, error return, propagated `?`, and panic. `errdefer` registers cleanup that runs only when the function returns an error. Use `defer` for resources that must always be released, and `errdefer` for undoing partial work: freeing a buffer you were about to hand to the caller, rolling back a half-written record, and so on.

```va
const fmt = @import("fmt")

enum(error) E { Bad }

fn attempt(fail: bool): i32 | E {
    errdefer { _ = fmt.println("cleanup after failure", []) }
    defer { _ = fmt.println("always", []) }
    if fail { return E.Bad }
    return 42
}

fn main(): i32 {
    const a = attempt(false)
    if @is_error(a) { return 1 }
    const b = attempt(true)
    if @is_error(b) { return a }
    return 2
}
```

Output:

```text
always
always
cleanup after failure
```

The success call runs only the `defer`. The failing call runs both, in reverse registration order: deferred blocks run last-in, first-out, across `defer` and `errdefer` together. This program exits with code 42.

Cleanup follows the obligation it was registered for. Scheduling `defer conn.close()` discharges the must-consume obligation (chapter 8): borrowing `conn` afterwards is fine, but finishing it again, moving it to another owner, or returning it is a compile error, because the cleanup would finish the same handle a second time. Reassigning the binding after the `defer` starts a fresh obligation for the new value, which must be finished or transferred on its own. `errdefer conn.close()` is the mirror image: the obligation is still owed on the success path, so returning `conn` to the caller is the transfer that discharges it, forgetting it on success is an error, and moving or finishing it before an error exit is an error because the cleanup would run on that exit.

Two rules keep cleanup predictable. The return value is taken before deferred blocks run, so a `defer` cannot change the result; it releases resources, it does not edit answers. And `?` is not allowed inside `defer` (`error[E0311]: postfix \`?\` is not allowed inside defer`): cleanup that can fail has nowhere to propagate to, so it must handle its own failure or panic.

## Discarding an error

Discarding an error union as a statement is a compile error, whether it is the last expression or has more code after it, because the error would vanish silently. Write `_ = f()` only when dropping it is deliberate:

```va-fragment
enum(error) E { Bad }

fn f(): i32 | E { return E.Bad }

fn main(): void {
    f()
}
```

```text
error[E0310]: this value can be an error ((i32 | E)), and the last expression of a function body is not returned automatically, so the error would be silently dropped. Propagate it with `?`, handle it with `switch`, or write `return` in front of it, or change the return type to `(i32 | E)`
```

The statement form with more code after it, `f()` on its own line followed by other statements, is the same `E0310` error, as is discarding a `void | E` result. Handle the error, propagate it with `?`, or check it with `@is_error`; silently dropping a failure is how programs end up in states nobody can explain. The explicit `_ = f()` remains available for the rare case where dropping the failure is truly intended, and it is spelled out so a reviewer can see the decision.

## Panics: when continuing is wrong

`panic("message")` is for bugs and broken invariants: states the program was never supposed to reach, where returning an error would only invite the caller to carry on with corrupt assumptions. A panic unwinds to the top of the program (or to the boundary of the enclosing task, see [Concurrency](12-concurrency.md)), running `defer` blocks on the way out, prints a backtrace, and exits with code 101. There is no way to catch one, and a panic never unwinds across a foreign-function boundary (see [Systems and FFI](13-systems-and-ffi.md)); if a failure is recoverable, it belongs in an error union. `assert(cond, "message")` is the everyday spelling: if the condition is false, the program panics with your message.

```va
const fmt = @import("fmt")

var g: i32 = 0

fn boom(): void {
    defer {
        unsafe { g = g + 1 }
        _ = fmt.println("defer ran g={}", [unsafe { g }])
        unsafe { g = g + 100 }
    }
    errdefer {
        _ = fmt.println("errdefer ran", [])
        unsafe { g = g + 10 }
    }
    panic("boom")
}

fn main(): i32 {
    boom()
    return 0
}
```

Output, with the panic report on standard error:

```text
defer ran g=1
thread 0 panicked: boom at prog.va:15:5

stack backtrace:
   0: boom
   1: main
```

The process exits with code 101, and the file name in the report is whatever you saved the program as. Note what ran and what did not: `defer` ran during the unwind, `errdefer` did not, because a panic is not an error return. The same holds when a checked operation panics (overflow, an out-of-bounds index, division by zero, a `null` unwrap, a failed `assert`): `defer` runs, `errdefer` does not. (The `unsafe` blocks around the mutable global `g` are explained in [Memory](08-memory.md).)

Choosing between an error and a panic:

- Could a reasonable caller recover, retry, or report this to a user? It is an error. Bad input, missing files, and full disks live here.
- Does it mean the program's own logic is wrong, so any continuation is built on a lie? It is a panic. Impossible states and violated internal invariants live here.
- When in doubt at a library boundary, return an error. The caller knows more about whether the failure matters than you do.

## General unions

The `|` syntax is not only for errors. A general union such as `i32 | str` holds a value of one of its member types, and `switch` narrows by member type:

```va
fn describe(x: i32 | str): i32 {
    switch x {
        case i32 { return x }
        case str => |s| { return 7 + i32(s.len) - i32(s.len) }
    }
}

fn main(): i32 {
    return describe(35) + describe("hi")
}
```

This program exits with code 42. Inside `case i32`, `x` itself is narrowed to `i32`. The arrow form, `case str => |s|`, binds the payload under a new name `s` of type `str`. Both forms work for plain member types; named and applied member types take the arrow form, so they cannot be confused with record patterns. This fragment shows the named form, and `case []i32 => |xs|` works the same way for applied types:

```va-fragment
struct Point { x: i32, y: i32 }

fn describe(v: i32 | Point): i32 {
    switch v {
        case i32 { return v }
        case Point => |p| { return p.x + p.y }
    }
}
```

A union `switch` must cover every member or add an `else` arm. Without one, the compiler names what is missing:

```va-fragment
fn describe(x: i32 | str): i32 {
    switch x {
        case i32 { return x }
    }
}
```

```text
error[E0316]: non-exhaustive switch over (i32 | str): missing `case str`, or add an `else` arm
```

For a single test, `if x is T` narrows in both branches: the then branch sees `x` as `T`, and the else branch sees the remaining members. With two members, the else branch sees the other member directly:

```va
fn describe(x: i32 | str): i32 {
    if x is str {
        return i32(x.len) + 35
    } else {
        return x + 2
    }
}

fn main(): i32 {
    return describe("hello") + describe(0)
}
```

This program exits with code 42. In the then branch `x` is a `str`, so `x.len` is available (it is a `usize`, hence the explicit `i32(...)` conversion); in the else branch `x` is the remaining member, `i32`.

Narrowing lasts only while the value is untouched. Assigning to a narrowed name ends the narrowing, because the new value might be a different member:

```va-fragment
fn describe(x: i32 | str): i32 {
    var y: i32 | str = x
    if y is i32 {
        y = "now text"
        return y
    }
    return 7
}
```

```text
error[E0300]: return value: expected i32, found (i32 | str). These are different types and VA does not convert between them automatically
```

After the assignment, `y` is the full union again, and returning it as an `i32` is rightly rejected.

### Narrowing everywhere a check can appear

Every check form narrows in every position where its outcome is known: both `if` branches, after an early `return`, on the right side of `&&` and `||`, inside a `while` body, and after a `while` loop whose condition is the check. Naming the check does not lose it:

```va
enum(error) ParseError { Empty }

fn parse(n: i32): i32 | ParseError {
    if n == 0 { return ParseError.Empty }
    return n
}

fn main(): i32 {
    const v = parse(42)
    const ok = !@is_error(v)
    if !ok { return 1 }
    return v
}
```

This program exits with code 42. The alias stops narrowing if `v` is assigned after the check, because the saved answer may no longer describe it. Comparing an optional against `null` narrows the same way: after `if maybe == null { return 1 }`, `maybe` is the contained type.

A field every union member has is readable on the union itself. When that field has a different literal type in each member, it is a discriminant: comparing it selects the member.

```va
struct Circle { pub kind: "circle", pub radius: i32 }
struct Square { pub kind: "square", pub side: i32 }

fn measure(shape: Circle | Square): i32 {
    if shape.kind == "circle" { return shape.radius }
    return shape.side
}

fn main(): i32 {
    return measure(Square { kind: "square", side: 42 })
}
```

This program exits with code 42. In the `if` branch `shape` is a `Circle`; after it, the only remaining member is `Square`. A field only some members have, like `radius` on the union itself, is rejected until you narrow.

Checks compose in one condition, and `is` names a member at any layer. On a `?i32 | E`, `v is i32` tests success, present, and `i32` together, and `!@is_error(v) && v != null` narrows to the same `i32`:

```va
enum(error) LookupError { BadKey }

fn lookup(n: i32): ?i32 | LookupError {
    if n == 0 { return LookupError.BadKey }
    if n == 1 { return null }
    return n
}

fn main(): i32 {
    const a = lookup(20)
    if !(a is i32) { return 1 }
    const b = lookup(22)
    if @is_error(b) || b == null { return 2 }
    const miss = lookup(1)
    if miss is i32 { return 3 }
    return a + b
}
```

This program exits with code 42. In each branch the value is a plain `i32`, with both the error layer and the optional layer removed by the one check.

Switch exhaustiveness follows the same flow. A variant an earlier check already ruled out, or a switch arm that returned, needs no arm again:

```va
enum Color { Red, Green, Blue }

fn score(c: Color): i32 {
    if c == Color.Red { return 1 }
    return switch c {
        case Color.Green { 20 }
        case Color.Blue { 2 }
    }
}

fn main(): i32 {
    return score(Color.Green) + score(Color.Blue) + 20
}
```

This program exits with code 42. The switch lists only `Green` and `Blue`, because `Red` returned above it and cannot arrive. Assigning to `c` after the check would put `Red` back, and the compiler would name it missing again.

Your own predicate can narrow too. Mark it with `#[narrows(param, Type)]`:

```va
enum(error) ParseError { Empty }

fn parse(n: i32): i32 | ParseError {
    if n == 0 { return ParseError.Empty }
    return n
}

#[narrows(x, i32)]
fn parsed(x: i32 | ParseError): bool { return !@is_error(x) }

fn main(): i32 {
    const v = parse(42)
    if parsed(v) { return v }
    return 1
}
```

This program exits with code 42. The attribute is a promise the compiler trusts, the same way a type predicate works in TypeScript: when the call returns true, the argument has the named type, and when it returns false, the argument has the remaining type. Write the body so the promise is true; the compiler checks the body as ordinary code but does not prove the promise.

## Optionals: values that may be absent

Absence is its own concept, separate from failure. `?T` is an optional: a `T`, or `null`. Use it when "there is no value" is a normal answer, not a failure: a lookup that found nothing, a field that was never set.

The working pattern for reading an optional is the binding form of `if`. `if (maybe) |v|` runs the block with `v` bound to the contained value when one is present:

```va
fn pick(maybe: ?i32): i32 {
    if (maybe) |v| {
        return v
    } else {
        return 7
    }
}

fn main(): i32 {
    return pick(35) + pick(null)
}
```

This program exits with code 42. The binding is a fresh name with type `i32`, so inside the block there is no optional left to worry about. Comparing against `null` directly (`if maybe == null`) also works when the absent case is the interesting one.

Optionals are also how pointers express absence. A plain `*T` is never null in safe code; a pointer that may be absent is `?*T`, and the binding form unwraps it the same way:

```va-fragment
fn read(maybe: ?*i32): i32 {
    if (maybe) |p| { return unsafe { *p } }
    return 7
}
```

Calling `read(&x)` for an `x` holding 35 yields 35, and `read(null)` yields 7. Dereferencing the pointer needs `unsafe`, for reasons [Memory](08-memory.md) explains; the optional check is what guarantees the pointer is present at all. Unwrapping a `?*T` gives the `*T` value it holds; it never gives a pointer into the optional itself, and `&maybe.?` is rejected for any optional, as [Memory](08-memory.md) explains. A `?*T` is the same size as a `*T`: `null` is address 0, so it crosses a C boundary as a plain pointer. `??*T` is larger, because the inner optional can itself be `null` and needs a tag to tell that apart from an absent outer value.

When you are certain a value is present, `maybe.?` asserts it: it yields the value, and panics if the optional is `null`. This fragment panics with `unwrap of null optional` and exits with code 101:

```va-fragment
fn main(): i32 {
    const maybe: ?i32 = null
    return maybe.?
}
```

Reserve `.?` for places where `null` would mean a bug in your own logic, the same standard as `panic`. If `null` is a realistic input, use the binding form and handle it.

> Status note: the intended fallback spelling is `maybe || fallback`, yielding the contained value or the fallback when the optional is `null`. At the time of writing that expression is broken: on `null` it panics with `unwrap of null optional` instead of yielding the fallback. Until it is fixed, write the binding form above, which says the same thing and works.

## Absence and failure together

Absence and failure compose: `?T | E` is a value, or `null`, or an error. Returning a plain `T` from such a function is a success carrying that value, returning `null` is a success carrying absence, and only returning an error variant is a failure:

```va
enum(error) LookupError { BadKey }

fn lookup(n: i32): ?str | LookupError {
    if n == 0 { return null }
    if n == 1 { return "found" }
    return LookupError.BadKey
}

fn main(): i32 {
    const hit = lookup(1)
    if @is_error(hit) { return 1 }
    if hit == null { return 2 }
    const miss = lookup(0)
    if @is_error(miss) { return 3 }
    if miss != null { return 4 }
    if @is_error(lookup(2)) { return 42 }
    return 5
}
```

This program exits with code 42. Check `@is_error` first; where it is false, the value is a `?str` and the optional forms above apply.

## Common mistakes

- **Reaching for exceptions.** There is no `try` or `catch` to reach for. If a call can fail, its type says so, and you either check it with `@is_error`, propagate it with `?`, or switch over it.
- **Propagating into a function that cannot carry the error.** The fix is in the signature: add the error to your return type, merge the sets, or handle and translate the error yourself. The E0311 diagnostics above name both versions of this mistake.
- **Switching non-exhaustively.** Closed error sets and unions both demand every case or an `else`. When the compiler names a missing case, prefer adding the case over adding `else`, so the next new variant gets a decision too.
- **Using `panic` for expected failure.** A panic cannot be caught, so a library that panics on bad input takes the whole program down with it. Return an error and let the caller choose.
- **Using `.?` for expected absence.** Same shape, smaller scale: if `null` can legitimately arrive, bind it with `if (maybe) |v|` and handle both sides.
- **Discarding an error union.** Both the last-expression form and the plain statement form are compile errors (E0310). Every error deserves a decision: handle it, propagate it, or write `_ = ...` to discard it explicitly.

## Summary

- Errors are values. `T | E` is a success value or an error from the closed `enum(error)` set `E`; `T | error` accepts any error.
- `@is_error(x)` checks an error union and narrows `x` in each branch. `switch` over a narrowed error must be exhaustive.
- Postfix `?` propagates an error to the caller, and requires the enclosing function to return an error union that carries it. Error sets merge with `|`, as in `i32 | A | B`.
- `void | E` is success-or-failure with no payload. `main` may return it; an error reaching the top prints `error: main returned an error` and exits with code 1.
- `defer` runs on every exit, including panics from checked operations; `errdefer` runs only on error return. Both run last-in, first-out. Discarding an error union as a statement is a compile error (E0310); `_ = ...` is the explicit discard.
- `panic` and `assert` are for bugs, exit with code 101, and cannot be caught.
- General unions narrow by member type in `switch` and with `if x is T`; assigning to a narrowed name ends the narrowing.
- `?T` is a value or `null`. Read it with `if (maybe) |v|`; assert with `.?` only when absence would be a bug. Pointers express absence as `?*T`, never as a null `*T`.

Next, [Memory](08-memory.md) covers where values live, how slices borrow them, and what `unsafe` actually permits. Type-level machinery, including how union member types can be computed, is in [Type functions and comptime](09-type-functions-and-comptime.md).

## Exercises

1. Extend `ParseError` with a `Negative` variant, return it for negative inputs, and update every `switch` over it until the program compiles again. Notice which sites the compiler points at, and which it does not.
2. Write `fn clamp_parse(n: i32): i32` that calls `parse`, returns the parsed value on success, and returns a sensible default for each error instead of propagating. Then write a second version returning `i32 | ParseError` that propagates with `?`, and compare what each caller has to know.
3. Write a function returning `?i32` that finds the first element of a `[]i32` greater than a threshold, or `null` when there is none. Read the result with the binding form in `main`, printing different messages for found and not found. (Slices are introduced properly in [Memory](08-memory.md); indexing and `.len` are enough here.)
4. Take the `attempt` example and add a second `errdefer` and a second `defer`, each printing its own line. Predict the order for the success and failure calls before you run it.
