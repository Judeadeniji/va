# Functions and control flow

Functions are how a VA program is organized, and control flow is how it decides what to do next. This chapter covers declaring and calling functions, returning values, `if` and `switch` expressions, loops, `defer` and `errdefer`, closures, and the panic family: `assert`, `unreachable`, and `panic`.

Two ideas run through everything below. First, leaving a function with a value is always spelled `return`. Second, `if` and `switch` are expressions: they can produce a value, and when they do, the last expression of each arm is that value. Keeping those two rules separate is most of learning VA control flow.

Every complete program here compiles and runs as shown, with its output in the block after it, except the ones in "Common mistakes", which fail on purpose so you can see the real diagnostic. Short pieces of code that are not complete programs are marked as fragments. Programs here propagate the possible printing error with `?`, as in chapter 1, instead of discarding it with `_ =` as the last two chapters did; [Errors and optionals](07-errors-and-optionals.md) explains the mechanism properly. The one place discarding stays is inside `defer`, which has no caller to propagate to.

## Declaring and calling functions

A function declaration gives a name, typed parameters, a return type after a colon, and a body in braces. Arguments may be named at the call site, in any order, which is worth doing when two parameters have the same type and swapping them would still compile. The return type annotation may be omitted, in which case the compiler infers it from the explicit `return` expressions, for private and public functions alike; a function with no `return` of a value is `void`:

```va
const fmt = @import("fmt")
const io = @import("io")
fn add(a: i32, b: i32): i32 { return a + b }
pub fn double(n: i32) { return n * 2 }
fn greet(name: str, times: i32): void | io.IoError {
    fmt.println("{} x{}", [name, times])?
    return
}
fn main(): void | io.IoError {
    fmt.println("{}", [add(b: 2, a: 40)])?
    fmt.println("{}", [double(21)])?
    greet(times: 3, name: "va")?
    return
}
```

```text
42
42
va x3
```

Read `add`'s signature left to right: parameters `a: i32` and `b: i32`, then `: i32` is the return type. There is no arrow. Parameters always carry a type annotation, and they are immutable bindings, like `const`; assigning to a parameter is a compile error (``error[E0307]: cannot assign to `a` because it is immutable. Declare it as `var a = ...` if it needs to change``, for a parameter named `a`). If a function needs a changing local, it declares a `var` inside the body. A call-site name that matches no parameter is also an error: for `f(b: 1)` where `f` has no parameter `b`, the compiler reports ``error[E0302]: no parameter named `b```.

Return-type inference is a convenience, not the house style. Write the annotation in code other people read, and always in a public API: the signature is documentation, and an annotation is checked against every `return`, so a wrong-typed return is caught where it is written.

### No default arguments, but rest parameters exist

VA has no default parameter values: `fn f(a: i32 = 1)` is rejected by the parser with ``error[E0108]: expected `,` or `)` in parameter list, found `=``` (that signature is a fragment, not a program). If a parameter is sometimes absent, say so in the type with an optional ([Errors and optionals](07-errors-and-optionals.md)), or write two functions. A hidden default is exactly the invisible behavior VA avoids.

What VA does have is a rest parameter: `...name: T` as the final parameter collects any number of trailing arguments of type `T`. Inside the function, the name behaves like a read-only slice you can iterate:

```va
const fmt = @import("fmt")
const io = @import("io")
fn total(...xs: i32): i32 {
    var sum = 0
    for x in xs { sum += x }
    return sum
}
fn main(): void | io.IoError {
    const values = [1, 2, 3]
    fmt.println("{} {} {} {}", [total(1, 2, 3), total(), total(42), total(...values)])?
    return
}
```

```text
6 0 42 6
```

Rest parameters are homogeneous, there is at most one, and it comes last. To forward an existing array or slice, spread it with `...` as in `total(...values)` above: the spread fills the whole rest parameter, so it must be the only rest argument. Mixing individual rest values with a spread, or spreading twice, is a compile error; pass every value one by one instead. Fixed parameters before the rest parameter can still be filled normally, as in `g(100, ...values)` for `fn g(base: i32, ...xs: i32)` (a fragment). Writing a rest parameter anywhere but last, or writing two of them, is a compile error, because the rest parameter collects every trailing argument and nothing after it could be filled distinctly. Untyped C-style variadics exist only on `extern` declarations for FFI, never on ordinary VA functions, and the bare `...` there must also come last.

A function can return more than one value as a tuple, written with bracket types and bracket literals (`fn divmod(a: i32, b: i32): [i32, i32]`, returning `[a / b, a % b]`, destructured as `const [q, r] = divmod(47, 5)`; fragments). Tuples suit small, obvious groupings; once values need names to be understood, return a struct instead ([Structs, enums, and methods](06-structs-enums-methods.md)). Functions may call themselves. A direct call to the same function in tail position, where its result is returned unchanged (or it is a `void` call followed by `return`), is compiled as a loop in the same frame, so that shape recurses in constant stack, in every build mode. The exceptions keep ordinary calls and use stack per level: a function with a `defer` (the cleanup must run once per logical call), mutual recursion between two functions, a recursive result that is inspected before returning (including error-union propagation with `?`), and functions that take the address of a local or capture one in a closure. Deep non-tail recursion, like the `fib` in the exercises, uses stack like any other call chain. A panic inside a tail loop reports the function once in the backtrace, not once per iteration.

## Returning values

`return expr` leaves the function with `expr`. The last expression of a function body is never returned automatically: it is an ordinary expression statement, and its value is discarded. This is deliberate. Exit paths stay visible and searchable, and adding a statement after the final expression cannot quietly change what a function returns. Every path through a value-returning function must end in `return`, `panic`, `unreachable`, or a loop that never ends; a path that can fall off the end is a compile error (see "Common mistakes").

A `void` function may fall off the end, or leave early with a bare `return`. `void` is also a value, so `return void` is allowed wherever a `void` result is expected, which matters in error-union functions where bare `return` means success (chapter 7).

## `if` expressions

`if` is an expression. Used as a value, each arm block produces its last expression, and every arm must produce the same type. The condition must be `bool`: there is no truthiness, so `if 1` is a type error, and braces are always required. `else if` chains work in both the value form and the statement form, where arms run for their effect:

```va
const fmt = @import("fmt")
const io = @import("io")
fn main(): void | io.IoError {
    const n = 7
    const label = if n > 0 { "positive" } else { "not positive" }
    fmt.println("{}", [label])?
    if n < 0 { fmt.println("negative")? }
    else if n == 0 { fmt.println("zero")? }
    else { fmt.println("positive")? }
    return
}
```

```text
positive
positive
```

When an `if` produces a value, write the `else` arm: every path must produce the value, and the `else` makes that obvious. Because arms produce values implicitly, `return` in front of a whole `if` needs no `return` inside the arms: `return if n >= 0 { "non-negative" } else { "negative" }` is the idiomatic shape (fragment).

## `switch` expressions

`switch` is VA's one multi-way dispatch construct. It matches values, ranges, strings, booleans, and enum variants. There is no fallthrough: each arm is independent, and no `break` is needed or wanted. Like `if`, a `switch` used as a value takes each arm's last expression as that arm's value, and all arms must agree on the type.

Ranges use the same spelling as loop ranges: `0..60` excludes 60, `60..=100` includes 100. Strings match by content, with `else` for everything else. A `switch` must be exhaustive: for enums and booleans the compiler knows every case and checks that you covered them, while for open-ended types like `i32` and `str` an `else` arm is required. That exhaustiveness is the main reason to prefer enums over integer codes: add a variant, and every `switch` that forgot it stops compiling. Enums get their own treatment in chapter 6. Arms may also bind the matched value and add a guard with `if`; guards are evaluated in order:

```va
const fmt = @import("fmt")
const io = @import("io")
enum Color { Red, Green, Blue }
fn grade(score: i32): str {
    return switch score {
        case 0..60 { "fail" }
        case 60..=100 { "pass" }
        else { "invalid" }
    }
}
fn kind(cmd: str): str {
    return switch cmd {
        case "start" { "go" }
        case "stop" { "halt" }
        else { "unknown" }
    }
}
fn code(c: Color): i32 {
    return switch c {
        case Color.Red { 1 }
        case Color.Green { 42 }
        case Color.Blue { 3 }
    }
}
fn sign(n: i32): str {
    return switch n {
        case x if x > 0 { "positive" }
        case 0 { "zero" }
        else { "negative" }
    }
}
fn main(): void | io.IoError {
    fmt.println("{} {} {} {}", [grade(59), grade(60), grade(100), grade(101)])?
    fmt.println("{} {} {}", [kind("start"), kind("stop"), kind("pause")])?
    fmt.println("{}", [code(Color.Green)])?
    fmt.println("{} {} {}", [sign(5), sign(0), sign(-3)])?
    return
}
```

```text
fail pass pass invalid
go halt unknown
42
positive zero negative
```

Note that `case 0..59` would leave 59 unmatched and falling into `else`. The exclusive end does exactly what it says, so check boundaries when you write ranges. The arrow `=>` between a case and its block is optional when nothing is bound, and required when an arm binds a payload, as in enum payload matching (chapter 6) and error-union matching (chapter 7). A boolean switch is exhaustive with `case true` and `case false` and needs no `else`.

## Loops

There are two loop forms. `for` iterates a range or a collection, and `while` repeats while a `bool` condition holds. There is no C-style three-clause `for`, and no `loop` keyword: an unbounded loop is `while true`. `break` leaves the loop, `continue` skips to the next iteration, and a `while` loop can produce a value because `break` may carry one:

```va
const fmt = @import("fmt")
const io = @import("io")
fn main(): void | io.IoError {
    var total = 0
    for i in 0..5 { total += i }
    fmt.println("exclusive {}", [total])?
    total = 0
    for i in 0..=4 { total += i }
    fmt.println("inclusive {}", [total])?
    const xs = [10, 20, 12]
    total = 0
    for x in xs { total += x }
    fmt.println("array {}", [total])?
    var n = 0
    while n < 3 { n += 1 }
    fmt.println("while {}", [n])?
    total = 0
    for i in 0..10 {
        if i == 3 { continue }
        if i == 6 { break }
        total += i
    }
    fmt.println("skip and stop {}", [total])?
    var m = 1
    const found = while true {
        m *= 2
        if m > 40 {
            break m
        }
    }
    fmt.println("break value {}", [found])?
    return
}
```

```text
exclusive 10
inclusive 10
array 42
while 3
skip and stop 12
break value 64
```

`0..5` visits 0, 1, 2, 3, 4 and `0..=4` visits 0 through 4; both sum to 10, which is the point: pick the spelling that matches how you think about the boundary. The skip-and-stop total is 0 + 1 + 2 + 4 + 5: 3 was skipped, and the loop stopped at 6. The `while true` with `break m` replaces the `loop` construct some languages have.

### Labels

In nested loops, `break` and `continue` normally apply to the innermost loop. A label, written with a leading colon at the loop and at the use site, names the loop you mean:

```va
const fmt = @import("fmt")
const io = @import("io")
fn main(): void | io.IoError {
    var hits = 0
    :outer for _i in 0..3 {
        for j in 0..3 {
            if j == 1 { continue :outer }
            hits += 1
        }
    }
    fmt.println("{}", [hits])?
    var found = 0
    :search for i in 0..10 {
        for j in 0..10 {
            if i * j == 42 {
                found = i * 10 + j
                break :search
            }
        }
    }
    fmt.println("{}", [found])?
    return
}
```

```text
3
67
```

In the first nest, `continue :outer` abandons the rest of the inner loop as soon as `j` reaches 1, so only `j == 0` counts, once per `i`. In the second, `break :search` leaves both loops at the first pair with product 42, which is 6 and 7. Labels replace the flag variables other languages force on you here.

### Strings and bytes

Indexing a string gives its bytes as `u8` values, so `i32(s[0])` for `s = "abc"` is 97, and likewise 98 and 99 for the next two bytes. Status note: iterating a string directly with `for c in "abc"` does not yield the right values in the current compiler: every iteration produces the same wrong value instead of the next byte. Use indexing, or iterate a byte slice, until that is fixed. Memory, slices, and string layout are covered in [Memory](08-memory.md).

## `defer` and `errdefer`

Cleanup is easy to forget on exactly the paths you test least: the early return, the error return, the `break`. `defer` registers a statement or block to run when the enclosing scope exits, on every path. Deferred actions run in reverse registration order (last in, first out), matching the order resources were acquired. The return value is taken before deferred code runs, so a deferred block cannot change the result, only observe and clean up:

```va
const fmt = @import("fmt")
const io = @import("io")
fn cleanup(name: str): void {
    _ = fmt.println("cleanup {}", [name])
    return
}
fn work(): i32 | io.IoError {
    var x = 40
    defer cleanup("first registered")
    defer {
        x += 2
        _ = fmt.println("deferred x {}", [x])
    }
    defer cleanup("last registered")
    fmt.println("working")?
    return x
}
fn main(): void | io.IoError {
    const result = work()?
    fmt.println("result {}", [result])?
    return
}
```

```text
working
cleanup last registered
deferred x 42
cleanup first registered
result 40
```

Both forms appear here: `defer` followed by a call, and `defer` followed by a block. Note the last two numbers: the deferred block raised `x` to 42, but the result is still 40, because `return x` took its value before any deferred code ran. Use `defer` for cleanup, not for adjusting results. A `defer` inside a loop body is registered once per iteration and runs at the end of that iteration's block, not at the end of the function.

What a deferred block sees depends on how it uses each variable. A variable the block only reads is copied when the `defer` is registered, so later assignments and later shadowing cannot change what the block observes, and a loop variable keeps its per-iteration value. A variable the block assigns, writes through a field or index, takes the address of, or calls a pointer-receiver method on resolves at exit instead: the block runs against the binding itself, with its current state, and writes through it persist. That second rule is what makes the usual cleanup pattern work. In `defer unsafe { xs.deinit() }`, `deinit` takes `*List`, so registering the defer right after creating an empty list and pushing into it afterwards still frees the grown list at exit:

```va
const fmt = @import("fmt")
const mem = @import("mem")
const collections = @import("collections")
fn main(): void | error {
    var state = mem.heap.gpa()
    defer {
        const leaks = unsafe { state.deinit() }
        _ = fmt.println("leaks {}", [leaks])
    }
    const alloc = state.allocator()
    var xs: collections.List(i64) = collections.List(i64).init(alloc)
    defer unsafe { xs.deinit() }
    var x = 1
    defer { _ = fmt.println("snapshot x {}", [x]) }
    x += 1
    xs.push(10)?
    xs.push(20)?
    xs.push(30)?
    fmt.println("x now {}, len {}", [x, xs.len()])?
}
```

```text
x now 2, len 3
snapshot x 1
leaks 0
```

The snapshot rule cuts the other way for a plain read of a slice or string variable: `defer { unsafe { mem.free_slice(i64, alloc, xs) } }` frees the slice header as it was at registration, so growing `xs` and assigning the grown slice back to `xs` afterwards leaves the deferred free pointing at the old header. Register that defer after the final assignment, or take the address inside the block so the current header is read at exit (a fragment; chapter 8 covers slices and freeing):

```va-fragment
defer {
    const p = &xs
    unsafe { mem.free_slice(i64, alloc, *p) }
}
```

`errdefer` is the error-only twin. It runs when the enclosing block exits through an error (a returned error value, or `?` propagation from chapter 7), and not on normal exit. That is the allocate-then-might-fail pattern: release the resource if a later step fails, keep it if everything succeeds. `defer` and `errdefer` share one stack, so on an error exit both run in reverse registration order:

```va
const fmt = @import("fmt")
const io = @import("io")
enum(error) LoadError { Missing, Corrupt }
fn load(ok: bool): i32 | LoadError {
    errdefer { _ = fmt.println("rolling back") }
    defer { _ = fmt.println("always") }
    if !ok { return LoadError.Missing }
    return 42
}
fn main(): void | io.IoError {
    const a = load(true)
    switch a {
        case i32 => |v| { fmt.println("ok {}", [v])? }
        case LoadError => |_e| { fmt.println("err")? }
    }
    const b = load(false)
    switch b {
        case i32 => |v| { fmt.println("ok {}", [v])? }
        case LoadError => |_e| { fmt.println("err")? }
    }
    return
}
```

```text
always
ok 42
always
rolling back
err
```

On success only the `defer` ran. On failure the `defer` ran first (it was registered last), then the `errdefer`. The error-union syntax itself is chapter 7; here it is only the trigger. Two restrictions keep deferred code predictable: `return`, `break`, and `continue` are not allowed inside `defer` or `errdefer`, and the `?` operator is not allowed there either, because there is no caller left to propagate to. Handle the error inside the block instead, for example by discarding it explicitly with `_ =` when that is truly intended. Both mistakes appear below.

## Closures

A closure is a function value written inline. It captures local bindings from its surroundings by copy, and closures are ordinary values: they can be bound, passed, and called later. The closure type is written like a signature, `fn(x: i32): i32`, with named parameters:

```va
const fmt = @import("fmt")
const io = @import("io")
fn apply(f: fn(x: i32): i32, x: i32): i32 { return f(x) }
fn main(): void | io.IoError {
    const base = 40
    const add_base = fn(x: i32): i32 { return x + base }
    fmt.println("{}", [add_base(2)])?
    fmt.println("{}", [apply(add_base, 2)])?
    var n = 40
    const bump = fn(): i32 {
        n += 1
        return n
    }
    fmt.println("{}", [bump()])?
    fmt.println("{}", [n])?
    return
}
```

```text
42
42
41
40
```

Capture is by copy, and the copy is the closure's own: mutating `n` inside `bump` did not touch the outer binding, which still prints 40. There is no capture by reference and no hidden allocation. When a closure must outlive its frame or capture heap state, the allocation is spelled out with the `fn[alloc]` form, covered in [Memory](08-memory.md).

A named function is also a value. Binding it, passing it, or storing it in a struct field produces the same callable shape as a closure with no captures, so higher-order code does not care which form it received:

```va
const fmt = @import("fmt")
fn double(x: i32): i32 { return x * 2 }
fn apply(f: fn(x: i32): i32, x: i32): i32 { return f(x) }
fn main() {
    const f = double
    _ = fmt.println("{} {}", [f(21), apply(double, 21)])
}
```

```text
42 42
```

## Panic, `assert`, and `unreachable`

Some failures are bugs, not conditions to handle. `panic("msg")` aborts the current task with a message, a source location, and a stack backtrace, and the process exits with code 101. Deferred code still runs during unwinding; `errdefer` does not, because a panic is not an error return:

```va
const fmt = @import("fmt")
fn boom(): void {
    defer { _ = fmt.println("cleanup ran") }
    errdefer { _ = fmt.println("errdefer ran") }
    panic("boom")
}
fn main(): void {
    boom()
    return
}
```

The panic report goes to standard error, and the exit code is 101. The file name is whatever you saved the program as:

```text
cleanup ran
thread 0 panicked: boom at prog.va:5:5

stack backtrace:
   0: boom
   1: main
```

`assert(condition, "message")` panics with your message when the condition is false and does nothing when it is true, so `assert(1 + 1 == 2, "math works")` is a no-op that documents an invariant. `unreachable` marks a path that cannot happen; reaching it is an ordinary panic ("impossible branch reached"), not undefined behavior, and it counts as an exit path for return checking, which makes it the right ending for a function whose earlier branches already excluded every other case.

The same cleanup rule applies when a checked operation panics instead of an explicit `panic` call: integer overflow, an out-of-bounds index or slice, division by zero, unwrapping a `null` optional, a failed `assert`, and a reached `unreachable` all run the enclosing `defer` blocks on the way out, and none of them runs `errdefer`, because none of them is an error return.

Use `assert` for invariants you can state, `unreachable` for branches your own logic has already excluded, and error unions (chapter 7) for failures a caller might reasonably handle. A panic is for "this program is wrong", never for "this input was bad".

Statements after anything that never falls through are unreachable, and the compiler says so: after `panic(...)`, `unreachable`, `return`, `break`, `continue`, a call to a function declared `: never`, an `if` or `switch` whose every arm diverges, or a `while true` loop with no `break`. It is the error `E0503` in every build mode, greyed out in the editor with a remove fix. A conditional panic does not make the following code unreachable, and neither does `assert`, which returns normally when its condition holds.

## Common mistakes

### Forgetting `return`

Coming from a language with implicit returns, this is the classic first mistake. The program does not compile:

```va
fn add(a: i32, b: i32): i32 {
    a + b
}
fn main(): i32 { return add(1, 2) }
```

```text
error[E0314]: `add` can finish without returning a value of type i32. Add `return ...` on every path that reaches the end. The last expression is not returned automatically; write `return` in front of it if that is the value you meant.
  --> prog.va:1:4
  |
1 | fn add(a: i32, b: i32): i32 {
  |    ^^^
```

The same diagnostic covers a missing return on one branch: if any path can fall off the end of a value-returning function, you get this error naming the function.

### A non-exhaustive `switch`

Leaving a variant out does not compile either, and the diagnostic names what is missing:

```va
enum Color { Red, Green, Blue }
fn code(c: Color): i32 {
    return switch c {
        case Color.Red { 1 }
        case Color.Green { 2 }
    }
}
fn main(): i32 { return code(Color.Red) }
```

```text
error[E0316]: non-exhaustive switch over Color: missing Blue
  --> prog.va:3:12
  |
3 |     return switch c {
  |            ^^^^^^^^^^
```

Add the missing arm, or an `else` arm if the remaining cases truly share a result. Prefer listing every variant: the day someone adds a fourth color, this error is how they find your switch.

### `return` inside `defer`

Deferred code runs while the function is already leaving, so it cannot change where the function goes:

```va
fn f(): i32 {
    defer {
        return 1
    }
    return 42
}
fn main(): i32 { return f() }
```

```text
error[E0315]: return inside defer is an error
  --> prog.va:3:9
  |
3 |         return 1
  |         ^^^^^^^^
```

If cleanup needs to influence the result, compute the result after cleanup in ordinary code, or restructure so the value is decided before the `defer` is registered.

### `?` inside `defer`

For the same reason, error propagation has nowhere to go inside deferred code:

```va
const fmt = @import("fmt")
enum(error) E { Bad }
fn may_fail(): i32 | E {
    return 1
}
fn f(): i32 | E {
    defer {
        const x = may_fail()?
        _ = fmt.println("{}", [x])
    }
    return 42
}
fn main(): void {
    const r = f()
    switch r {
        case i32 => |v| { _ = fmt.println("ok {}", [v]) }
        case E => |e| { _ = fmt.println("err") }
    }
    return
}
```

```text
error[E0311]: postfix `?` is not allowed inside defer
  --> prog.va:8:19
  |
8 |         const x = may_fail()?
  |                   ^^^^^^^^^^^
```

Handle the result inside the block with a `switch`, or discard it explicitly with `_ = may_fail()` when ignoring the failure is the intended behavior. The explicit discard is the point: silence should be a decision, not an accident.

## Summary

- Signatures are `fn name(param: Type): ReturnType`. Parameters are immutable and always annotated; the return type may be omitted and inferred, but writing it is the recommended style.
- Arguments may be named. There are no default values. A final `...name: T` rest parameter collects homogeneous trailing arguments.
- Returning a value always takes `return`. The last expression of a function body is discarded, and every path must return.
- `if` and `switch` are expressions; each arm's last expression is its value, and all arms must agree on the type.
- `switch` has no fallthrough and must be exhaustive: list every enum variant, or add `else` for open-ended types. Ranges are `a..b` (exclusive) and `a..=b` (inclusive), in cases and in loops alike.
- Loops are `for x in iterable`, `for i in range`, and `while cond`. `break` and `continue` take optional `:label`s, and `break` in a `while` may carry a value.
- `defer` runs at scope exit on every path, last in first out, including panic unwinding. `errdefer` runs only on error exit. Neither may contain `return`, `break`, `continue`, or `?`. Variables only read in a deferred block are copied at registration; variables assigned or written through in the block, including pointer-receiver method calls such as `xs.deinit()`, resolve at exit against the binding's current state.
- Closures capture locals by copy and are ordinary values. Heap capture is explicit and belongs to [Memory](08-memory.md).
- `panic`, failed `assert`, reached `unreachable`, and panicking checked operations abort with a backtrace and exit code 101, running `defer` but not `errdefer`. Expected failures belong in error unions, next in [Errors and optionals](07-errors-and-optionals.md).

## Exercises

1. Write `fn clamp(n: i32, lo: i32, hi: i32): i32` using a single `return` of an `if` expression. Call it with named arguments in a scrambled order and print the results for inputs below, inside, and above the range.
2. Write a recursive `fib` and print `fib(15)`. Then write a grade function with `switch` ranges that returns "A" for 90 and above, "B" for 80 to 89, and so on down to "F", with `else` for out-of-range scores. Test both sides of every boundary.
3. Using labeled `break`, find the first pair `(i, j)` with both under 20 whose product is 221, and print the pair. Then remove the label and describe what changes.
4. Write a function that registers three `defer` blocks and one `errdefer`, returns an error on one path and a value on another, and predict the exact output order for both paths before running it.
5. Write `apply_twice(f: fn(x: i32): i32, x: i32): i32` and call it with a closure that captures a local multiplier. Verify that mutating the captured variable inside the closure leaves the outer binding unchanged.
