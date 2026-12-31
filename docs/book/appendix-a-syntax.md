# Appendix A: Syntax cheat sheet

This appendix is a reference, not a tutorial. Code blocks marked as
fragments are not complete programs; they show one construct in isolation.
Blocks fenced as plain `va` are complete programs that compile and run.
Indentation is 4 spaces, statements end at newlines, and there are no
semicolons anywhere in VA.

## Declarations

```va-fragment
const x = 42                    // runtime immutable, type inferred
const y: i32 = 42               // runtime immutable, type written
var total = 0                   // mutable
var count: i32                  // mutable, zero-initialized, annotation required
comptime const N = 42           // compile-time constant
const [a, b] = pair             // tuple destructuring, const or var required
_ = compute()                   // evaluate and discard
x = x + 1                       // reassignment of an existing var, never a declaration
```

```va-fragment
fn add(a: i32, b: i32): i32 {  // return type after a colon
    return a + b                // explicit return, always
}

pub fn exported(): void {       // pub exports from the module
    return
}

fn inferred(x: i32) {           // return type may be omitted and inferred
    return x
}

type Meters = f64               // type alias
extern "c" fn abs(x: i32): i32  // foreign function, call inside unsafe
pub extern "c" fn answer(): i32 {  // exported to C under its plain name
    return 42
}
```

Rules that bite: there is no `let` and no `val`. `const` and
`comptime const` require an initializer. A bare `name = expr` only reassigns
an existing `var`. Type declarations (`struct`, `enum`, `type`) take no
binding keyword. `main` may return `void`, an integer exit code, or
`void | SomeError` (not `i32 | SomeError`; wrap that in a helper and
unwrap it in `main`).

## Types

| Type | Meaning |
| --- | --- |
| `i8 i16 i32 i64` | Signed integers. |
| `u8 u16 u32 u64` | Unsigned integers. |
| `isize usize` | Pointer-sized integers. |
| `f32 f64` | Floating point. |
| `bool` | `true` or `false`. |
| `char` | One Unicode scalar value, not a byte. |
| `str` | Text: a byte slice with UTF-8 meaning. |
| `void` | No value. |
| `[N]T` | Array of N elements of T. |
| `[]T` | Slice: view over elements with a length. |
| `[]const T` | Read-only slice view. `[]T` converts to it implicitly; slicing a `const` array yields it. |
| `[T, U]` | Tuple. |
| `?T` | Optional: a T or `null`. A plain `T` converts to `?T` implicitly. |
| `*T` | Pointer to one T. Never null; use `?*T` if it may be absent. |
| `?*T` | Optional pointer: a `*T` or `null`. This is the nullable pointer. |
| `[*]T` | Pointer to many T. |
| `[*:0]T` | Sentinel-terminated many-pointer, for C strings (`[*:0]u8`). |
| `vec(T, N)` | Fixed-size vector of N lanes. T is a numeric scalar or `bool`; N is a power of two from 2 to 64. Literal: `vec(i32, 4) { 1, 2, 3, 4 }`. |
| `T \| E` | Error union, or general union of member types. |
| `fn (x: i32): i32` | Function type. |
| `fn[alloc](x: i32): i32` | Closure type with an allocated environment. Accepted in type position; returning a capturing closure is not yet implemented (chapter 8). |
| `type` | The type of types, for type functions. |

No implicit numeric conversion, ever. `i32` is not `i64`, an integer is not a
float. Convert with `T(x)` for safe widening-style casts, `@int_cast(x)` for
checked narrowing, `@truncate(x)` for deliberate wrapping (appendix B).

## Literals

```va-fragment
const a = 123                   // decimal
const b = 0xFF                  // hex
const c = 0o755                 // octal, no leading-zero form
const d = 0b1010                // binary
const e = 1_000_000             // underscores as separators
const f = 1.0                   // float (1 is an integer, 1.0 is a float)
const g = 1.5e-3                // float with exponent
const h = "text\n"              // string, escapes \n \t \\ \" \0 \xNN \u{...}
const i = r"no \escapes"       // raw string
const j = 'a'                   // char
const k = true                  // bool
const l = null                  // absent optional
const m = [40, 1, 1]            // array literal
```

No numeric suffixes: `10u32` is an error. Annotate the binding or cast.
Fenced strings are raw and multi-line, opened and closed by three backticks;
content is literal, with no escapes and no interpolation:

```va-fragment
const template = ```
    Hello, {name}!
    This is raw text.
    ```
```

## Operators and precedence

Tightest binding first. Bitwise operators sit between arithmetic and
comparison, fixing the classic C precedence trap.

| Level | Operators | Associativity |
| --- | --- | --- |
| 1 | `()` call, `[]` index, `.` member, postfix `?` propagate | left |
| 2 | unary `-` `!` `~` `&` address, `*` dereference | prefix |
| 3 | `*` `/` `%` remainder, `*%` wrapping, `*\|` saturating | left |
| 4 | `+` `-`, `+%` `-%` wrapping, `+\|` `-\|` saturating | left |
| 5 | `<<` `>>` shifts | left |
| 6 | `&` bitwise and | left |
| 7 | `^` bitwise xor | left |
| 8 | `\|` bitwise or | left |
| 9 | `==` `!=` `<` `<=` `>` `>=` | non-associative |
| 10 | `&&` | left |
| 11 | `\|\|` | left |
| 12 | `..` exclusive range, `..=` inclusive range | non-associative |
| 13 | `=` `+=` `-=` `*=` `/=` `%=` `&=` `\|=` `^=` `<<=` `>>=` `+\|=` `-\|=` `*\|=` | right, statement only |

Comparisons do not chain: `a < b < c` is a syntax error. Assignment is a
statement, not an expression, so `if (x = y)` cannot be written. `&&` and
`||` short-circuit. Evaluation order is left to right, each subexpression
exactly once. `x.?` asserts an optional is present and panics if it is null.
`is` tests union membership: `if x is i32 { ... }`. Plain `+`, `-`,
and `*` are checked and panic on overflow in debug and release-safe
builds. The wrapping forms (`+%`, `-%`, `*%`) wrap in every mode, and
the saturating forms (`+|`, `-|`, `*|`, with compound `+|=`, `-|=`,
`*|=`) clamp integer lanes and values and never panic. There is no
implicit scalar broadcast to a vector: `v + 1` is an error naming
`@splat`. Vector comparisons produce a `vec(bool, N)` mask, and `&&`
and `||` on masks are elementwise with no short-circuit. Status note:
the optional fallback form `v || fallback` currently panics with
`unwrap of null optional` when `v` is `null` instead of yielding the
fallback; use the if-binding (below) until that is fixed.

## Control flow

```va-fragment
if cond {
    do_thing()
} else if other {
    do_other()
} else {
    fallback()
}

const label = if total == 10 { 42 } else { 0 }   // if as expression

while n < 3 {
    n = n + 1
}

while true {                    // unbounded loop, break to exit
    break
}

for x in xs {                   // iterate elements
    total = total + x
}

for i in 0..5 {                 // 0,1,2,3,4 (exclusive end)
    total = total + i
}

for i in 0..=5 {                // 0..5 inclusive
    total = total + i
}
```

`break` and `continue` work as expected. Inside an `if` or `switch`
expression, each arm's last expression is its value. That implicit value
belongs to control flow only: function bodies still need explicit `return`.

```va-fragment
return switch c {
    case Color.Red { 1 }
    case Color.Green { 42 }
    case Color.Blue { 3 }
}
```

`switch` is exhaustive and has no fallthrough. It matches enum variants,
values, ranges (`case 1..10 { ... }`), and union member types, with an
optional `else` arm. A missing case is error E0316 naming what is missing.

## Structs, enums, methods

```va-fragment
struct Point {
    pub x: i32,                 // pub is per field
    pub y: i32,
    cache: i32                  // private by default
}

const p = Point { x: 40, y: 2, cache: 0 }

enum Color { Red, Green, Blue }             // tag-only
enum Priority: u8 { Low, High }             // explicit backing type
enum Shape {                                // payload variants, named fields
    Circle(radius: i32),
    Rect(w: i32, h: i32)
}

const s: Shape = Shape.Circle(radius: 6)    // named-field construction

return switch s {
    case Shape.Circle => |radius| { radius * radius }
    case Shape.Rect => |w, h| { w * h }
}
```

Enum values do not convert to integers implicitly. A method is defined
owner-qualified with its receiver named `self`; there are no `impl` blocks
and no classes. Generic owners declare binders in the head, and a concrete
head argument specializes one instantiation:

```va-fragment
fn Point.sum(self: *Point): i32 {
    return self.x + self.y
}

fn List(T: type).get(self: *List(T)): T { return self.items[0] }
fn List(u8).get(self: *List(u8)): u8 { return self.items[0] + 1 }

const total = p.sum()           // dot call, receiver first
```

`pub` on an item exports it from the module; a package exports only
what its entry re-exports. Unmarked declarations and methods stay in
their defining module, and unmarked fields stay in their defining
package. Types and values live in separate namespaces, so a type and
a value may share a name.

## Errors, optionals, unions

```va-fragment
enum(error) ParseError { Empty, TooBig }    // an error set

fn parse(n: i32): i32 | ParseError {        // error union return
    if n < 0 {
        return ParseError.Empty
    }
    return n
}

const v = parse(42)
if @is_error(v) {               // test and narrow
    return 1
}
return v                        // here v is i32

const w = parse(42)?            // propagate the error to the caller
```

There are no exceptions, no `try`, no `catch`. Postfix `?` returns the error
from your function now, or gives you the value. It only works when your
function's error type can carry the callee's error. Discarding an error
union silently is a compile error; handle it, propagate it, or discard
explicitly with `_ =`.

```va-fragment
fn find(n: i32): ?i32 {         // optional return
    if n > 0 {
        return n
    }
    return null
}

const v = find(42)
if (v) |value| {                // if-binding unwraps the optional
    return value
}
```

General unions narrow by member type:

```va-fragment
fn describe(x: i32 | str): i32 {
    switch x {
        case i32 { return x }
        case str => |s| { return 7 }
    }
}

if x is i32 {
    return x                    // x is i32 in this branch
}
```

Named member types take the arrow form, `case Point => |p|`, when they bind
a payload, so they cannot be confused with a record pattern
`case Point { x, y }`. Without a payload, `case Point { ... }` is a type
case when the brace opens the arm body. Assigning to a narrowed name ends
the narrowing.

Types themselves compare at compile time, and a conditional decided by a
type only typechecks the taken side:

```va-fragment
fn describe(T: type, x: T): i32 {
    if T == i32 { return x + 1 }
    switch T {
        case str { return i32(x.len) }
        else { return 0 }
    }
}
```

`T != str` and `@type_eq(A, B)` are the other spellings. A `switch` over a
type requires an `else` arm. Chapter 9 teaches the full form.

## Defer and errdefer

```va-fragment
defer {
    cleanup()
}
defer cleanup()                 // single-expression form
errdefer {
    rollback()
}
```

`defer` runs at scope exit on every path, including panic unwind.
`errdefer` runs only when the function returns an error. `return` inside
either is an error. The return value is taken before deferred blocks run, so
`defer` is for cleanup, not for changing a result.

## Closures

```va
fn main(): i32 {
    const base = 40
    const add_base = fn (x: i32): i32 {
        return x + base
    }
    return add_base(2)
}
```

A closure is `fn (params): Ret { body }` as a value. It captures locals from
the enclosing scope. A function that allocates is marked `fn[alloc]`, so
allocation is visible in the type; a closure that escapes its frame needs
that marking.

## Type functions (generics)

A parameter of type `type` makes a function generic. No `comptime` keyword
on the parameter, no angle brackets:

```va
fn max(T: type, a: T, b: T): T {
    if a > b { return a }
    return b
}

fn List(T: type): type {
    return struct { items: []T, len: usize }
}

const IntList = List(i32)

fn main(): i32 {
    const xs = IntList { items: [40, 2], len: 2 }
    return max(i32, xs.items[0], xs.items[1])
}
```

Each instantiation is checked on its own, and errors name the instantiation.
The same instantiation is the same type everywhere, however it is reached.
Methods can be generic too, with `self` after the type parameters. A `pub`
type function instantiates from another module through its import binding:
`helper.max(i32, ...)`, `helper.List(i32)`, and methods, ordinary and
generic, keep dot syntax across modules. Private templates stay private,
and a public template body may use its own module's private helpers.

## Imports

```va-fragment
const fmt = @import("fmt")          // standard library package, short path
const io = @import("io")
const helper = @import("./helper")  // sibling file, relative path
```

`@import` is a compiler intrinsic returning a module namespace; bind it with
`const` at file scope. There is no `import` keyword and no `std.` prefix.
Only `pub` items are visible across modules, and nothing is imported
implicitly: every package a file names needs its own `@import` in that
file. The fifteen standard library packages that exist today are `mem`,
`heap`, `collections`, `sync`, `backdrop`, `io`, `fmt`, `fs`, `math`,
`os`, `process`, `string`, `testing`, `thread`, and `time`, each a real
package with its own `va.toml` and `lib.va` entry (chapters 11 and 12).
There is no `net` or `debug` package. A package declares `entry` (the
importable module) and `bin` (the executable root) in `va.toml`, or
relies on the defaults; the convention is entry beside the manifest,
code in `src/`.

## Attributes versus intrinsics

Attributes use `#[...]` and attach to declarations. Intrinsics use `@name`
and are compiler builtins (appendix B). The two never mix: `@attr` and
`#[intrinsic]` are both wrong.

```va-fragment
#[deprecated("use new_fn instead")]
fn old_fn(): i32 {
    return 1
}

#[allow(unused)]
fn f(x: i32): i32 {
    return 1
}

#[align(16)]
struct Aligned { x: i32 }

#[packed]
struct Packed { x: u8, y: u32 }

#[c]
struct CLayout { x: i32, y: i64 }
```

An unknown attribute, or a known attribute on the wrong kind of declaration,
is an error naming both. The full set the compiler accepts today:
`#[deprecated("...")]` and `#[allow(name)]` on declarations,
`#[packed]`, `#[c]`, and `#[align(N)]` (power of two, 1 to 4096) on
structs, `#[inline]`, `#[inline(always)]`, `#[inline(never)]`,
`#[cold]`, `#[callconv("...")]`, and `#[link("lib")]` on functions,
and `#[tag("slow")]` on a test or bench.
`#[must_consume(using = [close, detach])]` on a struct, an enum, or a
type function returning one names the methods that finish a value of
that type (chapter 8); every listed method must exist in the defining
module with a `self: T` or `self: *T` receiver. `#[synchronized]` on a struct
is standard-library-only in this version: a user type cannot claim it.
Recognized but not yet implemented attributes (`#[blocking]`,
`#[naked]`, `#[interrupt]`, `#[no_rt]`, `#[max_stack]`,
`#[thread_local]`, field `#[align]`, enum `#[repr]`) are compile
errors rather than being silently ignored.

## Test and bench blocks

```va-fragment
test "addition works" {
    if add(1, 1) != 2 {
        panic("math is broken")
    }
}

bench "add" {
    const x = add(1, 2)
    _ = x
}
```

`test` is contextual, recognized only at item position, so `test` remains
usable as an ordinary identifier elsewhere. Run them with `va test` and
`va bench`, filter with `--filter TEXT` (chapter 14).

## Comments

```va-fragment
// line comment
/* block comment, /* nestable */ */

/// Documentation comment. Attaches to the next declaration
/// and is read by va doc.
pub fn documented(): void {
    return
}
```

Block comments nest, so commenting out code that contains a block comment
works. `///` doc comments attach to the following declaration. JSDoc-style
`/** ... */` blocks with `@param`, `@returns`, `@type`, `@deprecated`,
`@example`, and `@see` tags are the full documentation form; types written
in tags are checked against the declaration.

## Keywords

Reserved globally, with `test` contextual:

```text
fn var const type struct enum pub return if else
switch case for while break continue defer errdefer true false null
in is comptime extern asm unsafe error
```

Not keywords, and not syntax: `let`, `union`, `import`, `loop`, `as`,
`distinct`, `undefined`, `try`, `catch`, `val`. Each has a VA spelling:
`const`/`var`, `A | B`, `@import(...)`, `while true`, `T(x)`, a plain
`struct` wrapper, zero-initialization or `?T` starting at `null`, error
unions with `?`, and `const`. The compiler's diagnostic for the wrong
spelling names the right one (chapter 15).

## Unsafe

```va-fragment
var x = 42
const p = &x
unsafe {
    return *p
}
```

Checked operations in VA panic instead of invoking undefined behavior.
Manual allocator ownership is a contract, not a proof: safe VA code
can still double free and use freed memory, and mismatched allocator,
length, or alignment can corrupt memory. No zero-undefined-behavior
claim is made for safe code today. Raw pointer dereference, `extern` calls, direct allocator vtable
field calls, uninitialized allocation, forged view constructors, and
unchecked intrinsics live behind `unsafe { ... }`. Keep blocks
small and comment why the operation is sound. Forgetting the block is error
E0400 naming the operation.
