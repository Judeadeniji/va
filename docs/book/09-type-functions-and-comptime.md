# Type functions and comptime

So far, every function you have written works on one set of types. A `max` for `i32`
does not help with `f64`, and a list of `i32` is a different declaration from a list of
`str`. In many languages the answer is generics: a special parameter syntax, angle
brackets, and a second type system to learn.

VA takes a simpler route. Types are values that exist at compile time, and a function
can take a type as an ordinary parameter and return a type as an ordinary result. That
is the whole mechanism. There is no angle bracket syntax and no separate generic
language. This chapter covers type functions, compile-time constants with `comptime`,
and the intrinsics that inspect types and name declarations and variants. A later section shows type functions crossing
module boundaries; modules themselves are the subject of
[Chapter 10](10-modules-and-packages.md).

## A function that takes a type

Here is `max`, written once for every ordered type:

```va
const fmt = @import("fmt")
const io = @import("io")

fn max(T: type, a: T, b: T): T {
    if a > b {
        return a
    }
    return b
}

fn main(): void | io.IoError {
    fmt.println("{}", [max(i32, 40, 2)])?
    fmt.println("{}", [max(f64, 1.5, 2.5)])?
    return
}
```

Output:

```text
40
2.5
```

Read the signature as a normal function signature. `T: type` declares a parameter named
`T` whose type is `type`, the type of types. The other parameters use `T` where a type
is expected, and so does the return type. At the call site you pass the type first, as
an argument like any other: `max(i32, 40, 2)`. The compiler knows `T` is `i32` for that
call, so `a` and `b` must be `i32` and the result is `i32`.

Two things are deliberately absent:

- There is no `comptime` keyword on the type parameter. A type is
  always known at compile time, so marking it would say nothing. If you
  write `comptime T: type`, the compiler tells you to remove it:

```va-fragment
fn max(comptime T: type, a: T, b: T): T {
    if a > b {
        return a
    }
    return b
}
```

```text
error[E0322]: `comptime T: type` does not need the `comptime` keyword: a
`type` is always known at compile time. Write `T: type` instead
```

- There are no angle brackets. `fn max<T>(...)` is rejected with a
  diagnostic that points at the `<` and explains that a function cannot
  take type parameters in that form. The type goes in the parameter
  list, where every other parameter goes.

## Instantiation and monomorphization

Each distinct set of type arguments produces a distinct, concrete function. `max(i32,
...)` and `max(f64, ...)` are two functions in the compiled program, each checked and
optimized on its own. This is called monomorphization: one template in the source, one
real function per instantiation in the binary. There is no runtime type dispatch, no
boxing, and no cost for types you never instantiate. A type function that is never
called is never instantiated, so its body is not checked against any concrete type (you
may still get an unused-function warning).

Because each instantiation is checked on its own, errors name the instantiation that
caused them. Suppose you ask `max` to compare a struct, which has no ordering:

```va-fragment
struct P { x: i32 }

fn max(T: type, a: T, b: T): T {
    if a > b {
        return a
    }
    return b
}

fn main(): i32 {
    const p = P { x: 1 }
    const q = P { x: 2 }
    const r = max(P, p, q)
    return r.x
}
```

```text
error[E0305]: ordered comparison of P and P (in instantiation `max(P)`)
  --> main.va:4:8
  |
4 |     if a > b { return a }
  |        ^^^^^
  --> main.va:13:15
  = note: instantiated here
```

The error points into the template body, because that is where the bad comparison is,
and the note points at the call that instantiated it. When you see an error like this,
read it as: the template is fine for some types, but not for the type named in the
instantiation. There are no trait bounds or constraints to declare up front. If the body
only uses operations the type supports, the instantiation works.

## A function that returns a type

A type function can also build a new type and return it. The return type is `type`, and
the body returns a struct declaration as a value:

```va
const fmt = @import("fmt")
const io = @import("io")

fn List(T: type): type {
    return struct {
        items: []T,
        len: usize
    }
}

fn main(): void | io.IoError {
    const IntList = List(i32)
    const xs = IntList { items: [40, 2], len: 2 }
    fmt.println("{} {}", [xs.items[0], xs.len])?
    return
}
```

Output:

```text
40 2
```

`List(i32)` is a struct type with an `items` field of type `[]i32` and a `len` field.
Bind it to a name with `const`, then use that name the way you use any struct type,
including in a struct literal.

One sharp edge: you cannot write the literal directly against the call. `List(i32) {
items: [40], len: 1 }` is a parse error today, because the parser reads `List(i32)` as a
complete expression and then does not expect the `{`. Bind the alias first, as in the
program above. That is also clearer code: the alias names the type you mean.

The same instantiation is the same type, everywhere. A function can take `List(i32)` as
a parameter type, and a value built through the `IntList` alias is accepted:

```va
const fmt = @import("fmt")
const io = @import("io")

fn List(T: type): type {
    return struct { items: []T, len: usize }
}

fn first(xs: List(i32)): i32 {
    return xs.items[0]
}

fn main(): void | io.IoError {
    const IntList = List(i32)
    const xs = IntList { items: [40, 2], len: 2 }
    fmt.println("{}", [first(xs)])?
    return
}
```

Output:

```text
40
```

Different instantiations are different types, and VA does not convert between them.
Assigning a `List(i32)` where a `List(str)` is expected is an ordinary type error
that names both instantiations and says VA does not convert between them
automatically.

A type function can take more than one type parameter:

```va
const fmt = @import("fmt")
const io = @import("io")

fn Pair(A: type, B: type): type {
    return struct { first: A, second: B }
}

fn main(): void | io.IoError {
    const IntStr = Pair(i32, str)
    const p = IntStr { first: 42, second: "va" }
    fmt.println("{} {}", [p.first, p.second])?
    return
}
```

Output:

```text
42 va
```

Instantiations also nest: `List(List(i32))` is a list whose elements are lists of `i32`. This chapter's `List` is a plain struct, so nesting it is fine; the owning `collections.List` is must-consume, and nesting it inside another owning container is admitted, with teardown finishing the inner lists recursively (chapter 11). Note that you write the inner instantiation out in full. An alias bound with `const` names a type for literals, but it is not itself usable as a type argument or in a type annotation today. Write `List(List(i32))`, not `List(IntList)`.

## Generic methods

A method is a function whose first parameter is named `self` (Chapter 6). Combine that
with a type parameter and you get a generic method. The type parameter comes first, then
`self` with the instantiated type:

```va
const fmt = @import("fmt")
const io = @import("io")

fn List(T: type): type {
    return struct { items: []T, len: usize }
}

fn total(T: type, self: List(T)): usize {
    return self.len
}

fn main(): void | io.IoError {
    const IntList = List(i32)
    const xs = IntList { items: [40, 2], len: 2 }
    fmt.println("{}", [xs.total()])?
    return
}
```

Output:

```text
2
```

The call is ordinary dot syntax, `xs.total()`. You do not pass `i32` at the call site:
the compiler reads it from the type of `xs`, which is `List(i32)`, so `T` is `i32` for
this instantiation. This is the one place a type argument is inferred rather than
written, because the receiver already carries it.

## Compile-time constants

Type functions run at compile time because types only exist there. `comptime` extends
the same idea to values: a `comptime const` is computed during compilation and the
result is baked into the program.

```va
const fmt = @import("fmt")
const io = @import("io")

comptime const N = 3

fn main(): void | io.IoError {
    const xs: [N]i32 = [40, 1, 1]
    var total = 0
    for x in xs {
        total = total + x
    }
    fmt.println("{}", [total])?
    return
}
```

Output:

```text
42
```

Because `N` is known at compile time, it can appear where the compiler needs a constant,
such as an array length. With `comptime const N = 42` the type `[N]i32` is a 42-element
array, and an array literal with the wrong number of elements is an error that names the
expected count.

The initializer can do real work. A `comptime` block runs ordinary VA code during
compilation; `break` with a value gives the block its result:

```va
const fmt = @import("fmt")
const io = @import("io")

const LIMIT = comptime {
    var n = 1
    while n < 1000 {
        n = n * 2
    }
    break n
}

fn main(): void | io.IoError {
    fmt.println("{}", [LIMIT])?
    return
}
```

Output:

```text
1024
```

There is no second, restricted language for compile-time code. The evaluator runs the
same language, with a step limit so a runaway loop becomes a compile error instead of a
hang:

```text
error[E0318]: comptime const `N` cannot be computed at compile time:
compile-time evaluation ran too long (over a million steps); simplify
the initializer or compute it at runtime with a plain `const`
```

## Materializing comptime values

A value computed at compile time has to become a value in the running program. This is
called materialization, and it works for the plain data you would expect: numbers,
booleans, strings, and structs built from them. A common pattern is a configuration
value derived from a type:

```va
const fmt = @import("fmt")
const io = @import("io")

struct Cfg { size: usize, name: str }

fn make_config(T: type): Cfg {
    return Cfg { size: @size_of(T), name: "cfg" }
}

comptime const cfg = make_config(i64)

fn main(): void | io.IoError {
    fmt.println("{} {}", [cfg.size, cfg.name])?
    return
}
```

Output:

```text
8 cfg
```

`make_config` takes a type, inspects it with `@size_of`, and returns a struct. The call
happens at compile time, the string `"cfg"` materializes as static data, and at runtime
`cfg` is just a constant struct. The same call also works bound with a plain `const` at
module scope, because a type argument is always a compile-time value.

The limits are the ones that have to exist:

- Runtime values cannot participate. A `comptime const` whose
  initializer reads a `var` or any other runtime value is rejected:

```va-fragment
fn f(x: i32): i32 {
    return x + 1
}

fn main(): i32 {
    var y = 41
    comptime const z = f(y)
    return z
}
```

```text
error[E0318]: comptime const `z` must be known at compile time, but its
initializer uses a runtime value. Use literals, other comptime consts,
@size_of/@align_of/@offset_of, or a plain `const` for a runtime value
```

- Pointers do not materialize. An address only means something in a
  running process, so a comptime value cannot contain one. Taking the
  address of a local in a `comptime const` initializer gets the same
  diagnostic as above.
- Evaluation is bounded. The step limit above also bounds how much
  work, and therefore how large a value, compile-time evaluation can
  produce. If you hit it, compute the value at runtime instead.

## Inspecting types with intrinsics

Intrinsics are compiler-provided operations prefixed with `@`. They are not functions:
they cannot be shadowed, passed around, or stored. Four of them inspect type layout,
and all four are compile-time constants:

```va
const fmt = @import("fmt")
const io = @import("io")

struct Point { x: i32, y: i64 }

fn main(): void | io.IoError {
    fmt.println("{} {} {}", [@size_of(i64), @align_of(i64), @offset_of(Point, y)])?
    fmt.println("{}", [@size_of(Point)])?
    return
}
```

Output:

```text
8 8 8
16
```

- `@size_of(T)` is the size of `T` in bytes, as a `usize`.
- `@align_of(T)` is the alignment requirement of `T` in bytes.
- `@offset_of(T, field)` is the byte offset of a field inside a
  struct. The field name is written bare, not as a string.
- `@type_info(T)` returns a small struct with `size` and `align` fields, both `usize`. For `Point` above, `@type_info(Point).size` is 16 and `.align` is 8. It is compile-time only; there is no runtime reflection.

These are the tools systems code uses to check layout assumptions at compile time
instead of discovering them at runtime. Chapter 13 uses them alongside the C layout
attribute.

Two more intrinsics produce names at compile time. `@name_of` takes a declaration,
written but not evaluated, and returns its last identifier as a `str`. `@variant_of`
takes an enum value and returns the name of its variant:

```va
const fmt = @import("fmt")
const io = @import("io")

enum Color { Red, Green }

fn List(T: type): type {
    return struct { items: []T, len: usize }
}

fn main(): void | io.IoError {
    const color = Color.Green
    fmt.println("{} {} {} {}", [@name_of(color), @variant_of(color), @name_of(List(i32)), @name_of(Color.Green)])?
    return
}
```

Output:

```text
color Green List Green
```

Read the four results in order. `@name_of(color)` names the binding, so it is
`"color"`, while `@variant_of(color)` names the value it holds, `"Green"`.
`@name_of(List(i32))` names the type function, `"List"`, not the instantiation.
`@name_of(Color.Green)` is `"Green"`, the last identifier as written. Both work in
`comptime const` position, which makes them useful for generated labels and error
messages that stay in step with the code. `@name_of` needs a declaration: a literal
or a call result is rejected, with a diagnostic suggesting the declaration form.
`@variant_of` needs an enum value; error enums and the `builtin` target enums count.

The full intrinsic list, including casts and bit operations, is in [Appendix
B](appendix-b-intrinsics.md).

## Comparing types

Types can be compared. `T == i32` asks whether the type parameter `T` is
exactly `i32`, and `T != str` asks whether it is not. The answer is a
compile-time `bool`: it costs nothing at runtime, and it can be stored in a
`comptime const`.

```va
const fmt = @import("fmt")
const io = @import("io")

fn describe(T: type, x: T): i32 {
    if T == i32 {
        return x + 1
    } else if T == str {
        return i32(x.len)
    } else {
        return 0
    }
}

fn main(): void | io.IoError {
    fmt.println("{} {}", [describe(i32, 41), describe(str, "hello")])?
    return
}
```

Output:

```text
42 5
```

The important part is what does not happen. In the `describe(str, ...)`
instantiation, the first branch contains `x + 1`, which makes no sense for a
string. It is not typechecked there, because the condition is known at
compile time and the branch is not taken. The untaken branch is still parsed,
so it cannot contain syntax errors, but its types are only checked in the
instantiations that take it. That is what makes type comparison useful: one
generic function can contain a different implementation per type, each checked
only where it applies.

The same pruning applies to `comptime if` with any condition the compiler can
evaluate, such as a size test:

```va-fragment
fn sized(T: type, x: T): i32 {
    comptime if @size_of(T) == 4 {
        return x + 1
    } else {
        return 0
    }
}
```

A plain `if` prunes when its condition depends on a type, as in `T == i32`,
`@type_eq(T, i32)`, or `@size_of(T) == 4`. An ordinary runtime condition
checks both branches, exactly as before.

Identity is nominal. Two structs with identical fields are different types,
while an alias is the same type as its target, and a type reached through a
re-export is the original declaration:

```va-fragment
struct P { x: i32 }
struct Q { x: i32 }
type UserId = i32

// P == Q is false, UserId == i32 is true.
```

Composite types compare by their parts: `[]u8` is not `[]const u8`, `?i32` is
not `i32`, `[4]i32` is not `[5]i32`, and `List(i32)` is not `List(str)`.
Write them on either side of the comparison, as in `T == []u8`,
`T == collections.List(i32)`, or `*str == T`. When the written form is awkward
in an expression, `@type_eq` takes full type syntax on both sides:

```va-fragment
if @type_eq([]const u8, T) {
    // T is a read-only byte slice in this instantiation.
}
```

With a value first, `@type_eq` reflects: `@type_eq(value, T)` asks whether
the type of `value` is `T`. The value is typechecked but not evaluated, so
asking about a call does not call it, and the branch prunes exactly like a
type comparison. Generic code can branch on the type of its argument
without naming the type parameter:

```va-fragment
fn describe(T: type, x: T): i32 {
    if @type_eq(x, i32) {
        return x + 1
    } else if @type_eq(x, str) {
        return i32(x.len)
    } else {
        return 0
    }
}
```

A union value reflects as the whole union until it is narrowed: for
`x: i32 | str`, `@type_eq(x, i32)` is false, and inside `if x is i32` it is
true. A literal reflects as its default type, so `@type_eq(42, i32)` is
true and `@type_eq(42, i64)` is false.

`switch` over a type selects one arm the same way. Only the selected arm body
is typechecked, case types themselves must exist, duplicate cases are an
error, and an `else` arm is required because there are always types the
switch does not name:

```va
const fmt = @import("fmt")
const io = @import("io")

struct Point { x: i32 }

fn code(T: type, x: T): i32 {
    switch T {
        case i32 { return x + 1 }
        case Point { return x.x }
        else { return 0 }
    }
}

fn main(): void | io.IoError {
    const p = Point { x: 4 }
    fmt.println("{} {} {}", [code(i32, 41), code(Point, p), code(bool, true)])?
    return
}
```

Output:

```text
42 4 0
```

A type function can choose the type it returns by comparing its parameter,
with `if` or with `switch`:

```va-fragment
fn Pick(T: type): type {
    if T == i32 { return str }
    return bool
}
```

`Pick(i32)` is `str` and `Pick(str)` is `bool`.

Comparing a type with a value is an error, and so is ordering types. To test
whether a union value currently holds one member, use `is`, as in `x is i32`;
that is a question about a value, not about two types.

## Type functions across modules

A type function is an ordinary exported item, so it crosses module boundaries the
same way other functions do: mark it `pub` in its module, then instantiate it through
the import binding in yours. This program is one file of a two-file example, `main.va`:

```va
const fmt = @import("fmt")
const helper = @import("./helper")
const io = @import("io")

fn main(): void | io.IoError {
    const IntList = helper.List(i32)
    const xs = IntList { items: [40, 2], len: 2 }
    fmt.println("{} {}", [helper.max(i32, xs.items[0], xs.items[1]), xs.total()])?
    return
}
```

The second file, `helper.va`, sits beside it:

```va
fn identity(T: type, value: T): T {
    return value
}

pub fn max(T: type, a: T, b: T): T {
    if a > b {
        return a
    }
    return b
}

pub fn List(T: type): type {
    return struct { pub items: []T, pub len: usize }
}

pub fn total(T: type, self: List(T)): usize {
    return identity(usize, self.len)
}
```

Output:

```text
40 2
```

Three instantiations happen in `main.va`, and none of them needed anything special.
`helper.max(i32, ...)` is a qualified generic call. `helper.List(i32)` builds a type,
bound to `IntList` for the literal exactly as in the same-module examples; you can
also write `helper.List(i32)` directly where a type is expected, such as a parameter
or variable annotation. And `xs.total()` is a generic method defined in `helper.va`,
called with dot syntax, with `T` read from the receiver as before.

The fields of `List` are `pub` here because `main.va` constructs the literal and reads
`xs.items`. Visibility is per field, as Chapter 6 covered: leave a field private and
only the defining module can touch it, generic or not.

Visibility works the same for the templates themselves. `identity` has no `pub`, so
`main.va` cannot call `helper.identity(i32, 42)`:

```text
error[E0202]: `identity` is private to module `./helper`, so it cannot be used here. Mark it `pub` in that module if it should be shared
```

But `total` can use `identity`, because a public template body may use its own
module's private helpers. The private helper stays an implementation detail of
`helper.va` even though `total` is instantiated in `main.va`.

The same instantiation is the same type however you reach it: directly through
`helper`, through a module that re-exports `helper` (Chapter 10), or from two modules
that both import `helper`. `helper.List(i32)` in one file and `helper.List(i32)` in
another denote one type, not two lookalikes, so a value built in one place is accepted
where the other place expects it.

## Common mistakes

- Writing `comptime T: type`. Remove the keyword; the diagnostic says
  so explicitly.
- Reaching for angle brackets out of habit. The type is a parameter:
  `fn max(T: type, a: T, b: T): T`, called as `max(i32, 40, 2)`.
- Forgetting the type argument at the call site. `max(40, 2)` does not
  infer `T` from the values; write the type.
- Writing a struct literal directly against an instantiation,
  `List(i32) { ... }`. Bind `const IntList = List(i32)` first.
- Using an alias where a type is expected, such as `const ys: IntList`
  or `List(IntList)`. Aliases name types for literals; in type
  positions, write the instantiation out: `List(i32)`.
- Feeding a runtime value into a `comptime const`. If the value is
  only known while the program runs, it is a plain `const`.
- Comparing a type with a value, as in `T == 42`, or ordering types
  with `<`. Types compare with `==` and `!=` only; a union value is
  tested with `is`.
- Forgetting the `else` arm in a `switch` over a type. The set of
  types is open-ended, so the compiler requires one.
- Forgetting `pub` on a type function another module should
  instantiate. It is private like any other item until you export it;
  the diagnostic names the module and the fix.

## Summary

- A type parameter is an ordinary parameter of type `type`:
  `fn max(T: type, a: T, b: T): T`. No `comptime` keyword, no angle
  brackets, and the type argument is passed explicitly at the call.
- A function returning `type` builds new types, such as
  `fn List(T: type): type`. Bind the result with `const` before
  writing literals.
- Each instantiation is monomorphized and checked on its own. Errors
  name the instantiation and point at the call that caused it.
- The same instantiation is the same type; different instantiations
  are different types with no conversion between them.
- A generic method puts the type parameter before `self` and is called
  with dot syntax; the receiver supplies the type argument.
- `comptime const` and `comptime` blocks compute values during
  compilation, under a step limit. Plain data, including strings and
  structs, materializes into the program. Runtime values and pointers
  cannot participate.
- Types compare at compile time: `T == i32`, `T != str`, and
  `@type_eq(A, B)`. `@type_eq(value, T)` reflects on a value: whether
  its type is `T`, without evaluating it. Identity is nominal, aliases expand, and an `if`
  or `switch` decided by a type comparison only typechecks the taken
  side, so each branch may use operations that only make sense for
  its type.
- `@size_of`, `@align_of`, `@offset_of`, and `@type_info` inspect
  type layout at compile time. `@name_of` names a declaration and
  `@variant_of` names an enum value's variant, both as compile-time
  `str` values.
- Type functions cross modules like other exported items: mark them
  `pub`, then call `helper.max(i32, ...)` or bind
  `helper.List(i32)`. Generic methods keep dot syntax, as ordinary
  imported methods do, private templates stay private, and a public
  template body may use its own module's private helpers. The same
  instantiation is the same type however it is reached. The standard
  library collections in chapter 11 and the `sync` containers in
  chapter 12 are type functions used exactly this way. A type
  function can also declare a must-consume obligation for every
  instantiation (chapter 8): `collections.List(T)` and
  `collections.Map(K, V)` do, finished by `deinit()`, so a
  `List(i32)` value is moved by copying and must be finished or
  transferred exactly once, whatever `T` is. Your own `List(T)`
  above declares no such obligation, so it stays plain copyable
  data.

## Exercises

1. Write `min` and a `clamp(T: type, x: T, lo: T, hi: T): T` using
   only comparisons. Call both with `i32` and `f64` values.
2. Extend `List` with a generic method `is_empty` that reports whether
   `len` is zero, and call it on a `List(str)`.
3. Write a type function `Box(T: type): type` returning a struct with
   one field, then nest it: a box of a box of `i32`. Print the inner
   value.
4. Use a `comptime` block to compute the sum of the integers from 1 to
   100 at compile time, and print it. Then make the loop run forever
   and read the diagnostic.
