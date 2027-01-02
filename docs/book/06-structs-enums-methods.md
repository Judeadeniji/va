# Structs, enums, and methods

VA has no classes. Data and behavior are separate: a `struct` is a named record with a fixed layout, an `enum` is a sum type with named variants, and behavior lives in ordinary functions. A method is defined owner-qualified, `pub fn Point.sum(self: *Point)`, and called with dot syntax, which gives you methods without inheritance, without virtual dispatch, and without hidden state.

This chapter covers structs, methods, interfaces as explicit values, enums, visibility, namespaces, layout, and the attributes you will meet on declarations. Error sets, which are enums with a twist, get a preview here and a full treatment in [Errors and optionals](07-errors-and-optionals.md).

Every complete program here compiles and runs as shown, with its output in the block after it, except the ones in "Common mistakes", which fail on purpose so you can see the real diagnostic. Short pieces of code that are not complete programs are marked as fragments. As in chapter 5, programs propagate the possible printing error with `?`; [Errors and optionals](07-errors-and-optionals.md) is the full treatment.

## Structs

A struct declaration names a record type and its fields. Fields are private by default; `pub` is per field, so you decide exactly what other modules may touch:

```va
const fmt = @import("fmt")
const io = @import("io")
struct Point { pub x: i32, pub y: i32 }

fn main(): void | io.IoError {
    var p = Point { x: 40, y: 2 }
    fmt.println("{} {}", [p.x, p.y])?
    p.x += 1
    fmt.println("{}", [p.x + p.y])?

    var a = Point { x: 1, y: 2 }
    var b = a
    b.x = 99
    fmt.println("{} {}", [a.x, b.x])?
    fmt.println("{}", [a == Point { x: 1, y: 2 }])?
    return
}
```

```text
40 2
43
1 99
true
```

Construction names every field: `Point { x: 40, y: 2 }`. Field order in the literal does not matter, because the names carry the meaning. When a local already has the field's name, the shorthand `Point { x, y }` works too. There are no constructors and no default field values: every field must be initialized at construction, and the compiler checks. A struct is a layout plus a name, nothing more.

Field mutation needs a `var` binding, as `p.x += 1` shows; mutating a field of a `const` is an error (see "Common mistakes"). The second half shows copy semantics: assigning `a` to `b` copied the value field by field, so changing `b.x` left `a` untouched, and `==` compares field by field. When you want shared mutation instead of a copy, pass a pointer, which is what methods usually do. Pointers and ownership are covered in [Memory](08-memory.md).

Passing a struct to a function copies it too, at every size. A parameter always holds the value the argument had when it was evaluated, left to right: if a later argument, a global, or another pointer writes the source during the call, the parameter does not change. Large structs may travel as a pointer behind the scenes for speed. Usually that pointer aims at the caller's own copy; when the compiler can prove nothing can write the source during the call, it may aim at the existing storage instead. Either way the parameter reads the call-time value, so the copy you wrote is the copy you get. A slice or `str` parameter travels as its pointer and length pieces behind the scenes; its layout in memory and its meaning do not change, and neither type crosses an `extern "c"` boundary as those pieces. There is no implicit context parameter either: allocators and backdrops are ordinary explicit parameters.

Structs nest, and access chains with dots:

```va
const fmt = @import("fmt")
const io = @import("io")
struct Point { pub x: i32, pub y: i32 }
struct Rect { pub origin: Point, pub w: i32, pub h: i32 }

pub fn Rect.area(self: Rect): i32 {
    return self.w * self.h
}

fn main(): void | io.IoError {
    const r = Rect { origin: Point { x: 1, y: 2 }, w: 6, h: 7 }
    fmt.println("{} {}", [r.origin.x, r.area()])?
    return
}
```

```text
1 42
```

The `area` function is a method, the next section. Note that two structs with identical fields are still different types. VA types are nominal: shape alone never makes values interchangeable, so a `Point` can never be passed where a `Vec2` is expected just because both have `x` and `y`.

### Private fields

A field without `pub` is private to its module. Inside the defining module it behaves like any other field; from another module it cannot be read or written. This fragment pair shows the usual pattern: the module exports a constructor function and an accessor, and keeps the representation to itself. First, the fragment for `account.va`:

```va-fragment
pub struct Account { balance: i32, pub name: str }

pub fn open(name: str, balance: i32): Account {
    return Account { balance: balance, name: name }
}

pub fn Account.funds(self: *Account): i32 {
    return self.balance
}
```

And the fragment for a caller in another module, saved beside `account.va`:

```va-fragment
const fmt = @import("fmt")
const io = @import("io")
const account = @import("./account")

fn main(): void | io.IoError {
    var a = account.open("va", 42)
    fmt.println("{} {}", [a.name, a.funds()])?
    return
}
```

That prints `va 42`. Reading `a.balance` from the caller instead fails with ``error[E0202]: field `balance` of `Account` is private, so it cannot be read here. Mark the field `pub` if it should be shared``. The method call is the interesting part: `a.funds()` resolves across the module boundary, because the receiver's type knows which module defined it. Ordinary and generic methods both keep dot syntax when imported, as [Type functions and comptime](09-type-functions-and-comptime.md) shows for the generic case,. Visibility still applies: the method must be `pub` to be callable from another module at all. Modules themselves are covered in [Modules and packages](10-modules-and-packages.md).

## Methods

A method is defined owner-qualified, with its receiver parameter named `self`. The receiver type is usually a pointer, `*Point`, so the method can read the value in place and, when needed, mutate it:

```va
const fmt = @import("fmt")
const io = @import("io")
struct Point { pub x: i32, pub y: i32 }
struct Counter { pub n: i32 }

pub fn Point.sum(self: *Point): i32 {
    return self.x + self.y
}

pub fn Counter.bump(self: *Counter): void {
    self.n += 1
    return
}

fn main(): void | io.IoError {
    var p = Point { x: 40, y: 2 }
    fmt.println("{}", [p.sum()])?

    var c = Counter { n: 41 }
    c.bump()
    fmt.println("{}", [c.n])?
    return
}
```

```text
42
42
42
```

`p.sum()` takes the address for you, in a single step between `T` and `*T`. The backing definition is not a free function, so there is no `sum(&p)` spelling to fall back on. `bump` shows the mutating case: `self` is a pointer, so `self.n += 1` changes the caller's counter. A by-value receiver, `self: Point`, is also allowed for small copyable types when a copy is what you mean.

A pointer receiver may mutate, so the receiver must be a place the caller may mutate. Calling `bump` on a `const` binding is an error naming the fix: declare the binding `var`. The same applies to a field of a `const` binding. A pointer-receiver call on a temporary is also an error, because the temporary has no storage the mutation could land in: bind the value first, then call the method on the binding. A by-value receiver on a temporary is fine, since it only reads a copy.

That is the whole method system. There are no `impl` blocks: methods are declared where functions are declared, and a method names its owner type in the definition and its receiver parameter `self`. There is no inheritance, no overriding, and no implicit dynamic dispatch. A method call is a function call whose target is known at compile time. A field and a method may share a name when the field is not a function: `a.balance` reads the field and `a.balance()` calls the method, which is how an accessor can carry the name of the private field it reports. A function-typed field with the same name as a method is a definition error, because the call would be ambiguous. Methods are not values: `const f = c.bump` is an error, and the fix is a closure that calls the method.

### Generic owners and binders

A generic owner declares its type parameters in the head, as binders: `pub fn List(T: type).deinit(self: *List(T))`. The binder is in scope for the whole definition, so the parameter list never retypes it. Writing the old form, `List(T).deinit(T: type, self: *List(T))`, is an error, and `va check --fix` moves the parameter into the head. Binders nest: `Pair(Box(T: type), B: type).m(self: Pair(Box(T), B))` binds `T` and `B`. A bare argument in the head is concrete, so `Pair(Box(T), B: type)` is not a binder for `T`: it specializes on the existing type `T` and binds only `B`, and if no type `T` exists the error suggests the binder spelling. Reusing one binder twice in a head, `Pair(T: type, T)`, is an error rather than a diagonal constraint: write two binders, or a concrete second argument. A binder may be unused, and it may shadow a type of the same name in scope.

The receiver must match the owner head position for position: `List(T: type).get(self: *List(T))`, never `self: *List(i32)` under a generic head. The receiver forms are `self: Owner` for a copy and `self: *Owner` for in-place access; `?*Owner`, `[]Owner`, and `**Owner` are errors naming the receiver forms. A read-only method that only inspects a small value takes it by value, so it can be called on a `const` binding. `self` comes first, before backdrop and allocator parameters, and it is named `self`, not `this`.

A method may introduce its own type parameters after the binders: `List(T: type).map(U: type, self: *List(T), f: fn(value: T): U)`. Generic methods also work on non-generic owners: `Counter.add(U: type, self: *Counter, value: U)`. At the call site, type arguments are never passed: `U` is inferred from the argument values, including literals and named arguments, and from the expected type when it appears only in the return type. So `const x: i32 = counter.make()` fixes the return-only parameter, while an unannotated binding that leaves it unknown is an error asking for the annotation. Passing it explicitly, `xs.map(i64, f)`, is an error naming the inference spelling.

### Specialization

A concrete head argument specializes the method for one instantiation:

```va
const fmt = @import("fmt")
const io = @import("io")

pub fn Box(T: type): type { return struct { pub value: T } }

pub fn Box(T: type).get(self: Box(T)): T { return self.value }
pub fn Box(u8).get(self: Box(u8)): u8 { return self.value + 1 }

fn main(): void | io.IoError {
    const b: Box(u8) = { value: 40 }
    const c: Box(i32) = { value: 1 }
    fmt.println("{}", [i32(b.get()) + c.get()])?
}
```

```text
42
```

The most specific matching definition wins, independent of definition order, including inside generic code and across modules. Partial specialization works the same way: `Map(str, V: type).str_init` applies only to string-keyed maps, and calling it on `Map(i32, V)` is an error naming the instantiation it exists on. A specialization must have exactly the generic signature with the concrete types substituted: same parameter names, same receiver form, same `unsafe`, same visibility, same method-introduced type parameters, same return type. Only the body may differ. Two definitions whose heads overlap without either being more specific, such as `Pair(i32, B: type).m` beside `Pair(A: type, str).m`, are a definition error naming a witness instantiation both would match. A specialization with no more general method is legal on its own.

An alias names the same type, so it shares the method set by identity. If `Bytes` is `List(u8)`, receiver methods defined on `List(T: type)` and on `List(u8)` both apply to a `Bytes` value. Defining a receiver method on the alias itself, `Bytes.get`, when `List` already has `get` is a duplicate definition error, never a specialization: write `List(u8).get` to specialize. Associated definitions on an alias, such as `FixedBytes.on_buf(buf)`, stay legal as constructors reached through the alias spelling.

### Associated definitions, owners, and visibility

A definition without `self` is an associated definition, reached through the type: `collections.List(i32).init(alloc)`, `collections.FixedString.on_buf(buf)`, `sync.Mutex(i64).init_page(0)`. Calling an associated definition on a value, or a receiver method on the type, is an error naming the other form. Plain module constructors stay ordinary functions where the module name already says it, such as `mem.heap.arena(backing, capacity)` and `mem.heap.gpa()`.

Methods may be defined on structs, enums, primitives, and generic owners. Records keep plain-function sugar: a free function whose first parameter is a record value can be called with dot syntax, but there is no owner head for a record. Union owners are not supported yet: narrow the union first, then call the method on the payload. A method cannot be `extern`, cannot be variadic, and cannot return a type from a receiver method: make that an associated definition or a plain type function. Assigning to `self` is an error: mutate through it, `self.n = 0`, or bind a local copy.

Several types in one module can share a method name such as `allocator()`, `reset()`, and `deinit()`; the receiver type selects the right definition. The backing definition is compiler-owned: it is not a module member, so it cannot be called, imported, or re-exported by a prefixed name from any package, including its own. Visibility governs receiver calls: `pub` methods are callable from other packages, and unmarked methods only inside their own package. Calling a non-`pub` method from another package names the visibility rule instead of reporting a missing field. An `unsafe` method, `pub unsafe fn Backdrop.raw_node(self: Backdrop): *u8`, may only be called inside an `unsafe` block; its documentation states the pointer validity, lifetime, and permitted use.

Methods belong to the package that defines the owner type. Defining a method on another package's type is an orphan-method error, because two packages could then define the same method with different meanings. Inside the owner's package, a method may live in a different module from the type. Owner-prefixed definitions are not methods: define the method owner-qualified instead.

## Interfaces as explicit values

VA has no trait or interface declarations, and no implicit satisfaction. An interface is an ordinary struct whose fields are function pointers, and a type satisfies it by explicitly constructing a value of that struct with matching functions. The dispatch table is a value you can see, pass, and store:

```va
const fmt = @import("fmt")
const io = @import("io")
struct Sink {
    pub write: fn(msg: str): void | io.IoError
}

fn emit(sink: Sink, msg: str): void | io.IoError {
    sink.write(msg)?
    return
}

fn main(): void | io.IoError {
    const prefix = "log: "
    const write = fn(msg: str): void | io.IoError {
        fmt.println("{}{}", [prefix, msg])?
        return
    }
    const console = Sink { write: write }
    emit(console, "ready")?
    return
}
```

```text
log: ready
```

`emit` knows nothing about consoles or prefixes. It takes a `Sink` value and calls the function inside it. The closure captures `prefix` by copy, as closures do (chapter 5), so the state an interface value needs travels inside its function fields.

The cost of explicitness is a small adapter per implementation: you write the function and construct the value. The benefit is that there is no hidden control flow. When you read `sink.write(msg)`, the function being called is the one stored in `sink`, put there by code you can find. Nothing is matched structurally behind your back, and there is no vtable you did not build. Standard library interfaces follow this same pattern, with private fields so safe code cannot forge one from a mismatched context and function set: `io.Reader` and `io.Writer` are structs with a context pointer plus function fields, built by adapter functions or, for a custom stream, by `io.reader_from_raw` and `io.writer_from_raw` inside `unsafe`, and called through receiver methods that take a backdrop first, such as `writer.write(bd, data)`. `mem.Allocator` is the same shape, built by concrete allocators through `mem.allocator_from_raw` inside `unsafe`. The allocator interface is the worked example in [Memory](08-memory.md), and the library chapter, [The standard library](11-standard-library.md), uses all three.

## Enums

An enum is a sum type: a value is exactly one of its variants, and a variant may carry named payload fields.

```va
const fmt = @import("fmt")
const io = @import("io")
enum Shape {
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Unit
}

fn area(s: Shape): f64 {
    return switch s {
        case Shape.Circle => |r| { 3.14159 * r * r }
        case Shape.Rect => |w, h| { w * h }
        case Shape.Unit { 0.0 }
    }
}

fn main(): void | io.IoError {
    const a = Shape.Rect(w: 2.0, h: 3.0)
    const b = Shape.Circle(radius: 1.0)
    fmt.println("{} {}", [area(a), area(b)])?
    fmt.println("{}", [a == Shape.Rect(w: 2.0, h: 3.0)])?
    fmt.println("{}", [a == b])?
    return
}
```

```text
6 3.14159
true
false
```

Payload fields are named in the declaration, `Circle(radius: f64)`, and named again at construction, `Shape.Rect(w: 2.0, h: 3.0)`. The names are not decoration: `w` and `h` are both `f64`, and the names are what stop you from swapping them silently. An unnamed payload such as `Circle(f64)` is a parse error (see "Common mistakes").

In a `switch`, a payload arm binds the fields with the arrow form: `case Shape.Circle => |r|` binds one field, `case Shape.Rect => |w, h|` binds two, in declaration order. The arrow is required when a payload is bound, and optional when it is not, as the `Unit` arm shows. The switch must be exhaustive over the variants that can still arrive, so adding a variant breaks every switch that has not considered it, at compile time, with the missing variant named. A variant an earlier check ruled out, as in `if c == Color.Red { return 1 }` before a switch over `c`, needs no arm again; [Errors and optionals](07-errors-and-optionals.md) shows the pattern. Equality with `==` compares the variant and its payload, as the last two lines show.

Enum values do not convert to integers implicitly. Tag-only enums, where no variant carries data, are the common case for states and modes:

```va
const fmt = @import("fmt")
const io = @import("io")
enum Color { Red, Green, Blue }

fn main(): void | io.IoError {
    const c = Color.Green
    fmt.println("{}", [c == Color.Green])?
    fmt.println("{}", [c != Color.Red])?
    fmt.println("{}", [i32(c)])?
    return
}
```

```text
true
true
1
```

The last line is the explicit conversion: `i32(c)` asks for the discriminant on purpose, counting from 0 in declaration order. What you cannot do is use a `Color` where an `i32` is expected and have it convert silently. That, too, is in "Common mistakes".

Where the expected type is already known, a member of that type may be written as leading-dot
shorthand: `var c: Color = .Green`, `return .Green` from a function returning `Color`,
`take(.Red)` where the parameter is a `Color`, or a type method such as
`var p: Point = .make(1, 2)` and `var xs: collections.FixedList(i32) = .on_buf(buf[0..4])`.
Anything after the dot must be a member of the declared type: an enum or error variant, or a
method callable on the type itself. Reassignment carries the binding type, annotated or
inferred, so `p = .make(3, 4)` and `xs = .on_buf(buf[0..2])` work after either declaration
form. With no expected type there is nothing to resolve against, so `var c = .Green` and
`var xs = .on_buf(buf)` are errors; write the type explicitly there. An instance method
cannot be shorthand, because shorthand has no receiver value: `.translated(1)` for a
`Point` is an error naming that, and `value.translated(1)` is the spelling. Fields are not
shorthand either. An optional or error-union expected type resolves through its payload, so
`var p: ?Point = .make(1, 2)` works.

Formatting an enum with `{}` prints that same backing integer, so `fmt.println("{}", [Color.Green])` prints `1`, and printing `builtin.os` on Linux prints `0` (with `const builtin = @import("builtin")` in the file, as with every package). When you want the variant name instead, ask explicitly with the `@variant_of` intrinsic: `@variant_of(Color.Green)` is `"Green"`, and `@variant_of(builtin.os)` is `"linux"` on a Linux target. (`@name_of` is the declaration-name intrinsic: `@name_of(Color.Green)` is also `"Green"`, because it names the variant declaration, but `@name_of(color)` for an enum local is `"color"`.) It works for payload enums and error enums too. Appendix B has the details.

### Error sets are enums

Writing `enum(error)` declares an error set: an enum whose values can travel in an error union, `T | E`. The full model, including the `?` operator, is chapter 7. The shape is worth seeing now, because it is the same enum machinery:

```va
const fmt = @import("fmt")
const io = @import("io")
enum(error) ParseError { Empty, TooBig }

fn parse(n: i32): i32 | ParseError {
    if n == 0 {
        return ParseError.Empty
    }
    return n
}

fn main(): void | io.IoError {
    const r = parse(42)
    switch r {
        case i32 => |v| { fmt.println("ok {}", [v])? }
        case ParseError => |_e| { fmt.println("failed")? }
    }
    return
}
```

```text
ok 42
```

## Visibility

Visibility has two levels. No modifier means a function, type, or method stays inside its defining module. `pub` makes it usable by other modules. A package still exports only what its entry re-exports, so a `pub` helper in an internal module is shared inside the package without becoming public API. Struct fields are the one difference: an unmarked field is visible inside the defining package, because the type itself can travel through the entry to other packages while its internals must not. A `pub` field is readable and writable wherever the type can be named.

```va
const fmt = @import("fmt")
const io = @import("io")
struct Token { value: i32 }

fn make(): Token {
    return Token { value: 42 }
}

fn main(): void | io.IoError {
    const t = make()
    fmt.println("{}", [t.value])?
    return
}
```

```text
42
```

`pub` on a struct exports the type; it does not export the fields. Each field needs its own `pub`, which is how the `Account` example above exports the type and the `name` field while keeping `balance` private. Methods are functions and take `pub` like any other function.

## Separate namespaces for types and values

Types and values live in separate namespaces, so a type and a value may share a name without shadowing bugs. The standard use is a constructor-style function named after its type:

```va
const fmt = @import("fmt")
const io = @import("io")
struct Meter { pub value: i32 }

fn Meter(n: i32): Meter {
    return Meter { value: n }
}

fn main(): void | io.IoError {
    const m = Meter(42)
    fmt.println("{}", [m.value])?
    return
}
```

```text
42
```

`Meter(42)` calls the function, `Meter { value: n }` constructs the struct, and `: Meter` names the type. The syntax at each position says which namespace is meant, so the shared name costs nothing. Use this for the one obvious way to build a type; use distinct names when there are several ways, so call sites say which one they chose.

## Layout

Struct layout is deterministic: fields in declaration order, each at its natural alignment, with padding inserted where alignment requires it. You can ask the compiler for the numbers with intrinsics. The `@` prefix marks a compiler intrinsic, never an attribute:

```va
const fmt = @import("fmt")
const io = @import("io")
struct Mixed { pub a: u8, pub b: i64, pub c: u8 }
struct Point { pub x: i32, pub y: i32 }

fn main(): void | io.IoError {
    fmt.println("size {}", [@size_of(Mixed)])?
    fmt.println("offset b {}", [@offset_of(Mixed, b)])?
    fmt.println("offset c {}", [@offset_of(Mixed, c)])?
    fmt.println("size Point {}", [@size_of(Point)])?
    fmt.println("align {}", [@align_of(Mixed)])?
    return
}
```

```text
size 24
offset b 8
offset c 16
size Point 8
align 8
```

`Mixed` is 24 bytes, not 10: `a` takes one byte, then seven bytes of padding so `b` starts at offset 8, its natural alignment, then `c` at offset 16 and trailing padding to a multiple of the struct alignment, 8. Field order is therefore a size decision. Grouping fields from largest alignment to smallest usually shrinks a struct, and `@size_of` is how you check instead of guessing. Layout is deterministic for a given compilation, but it is not a C ABI promise. Interop with C needs an explicit layout attribute, `#[c]`, covered in [Systems and FFI](13-systems-and-ffi.md); the full intrinsic list belongs to [Type functions and comptime](09-type-functions-and-comptime.md) and [Appendix A: syntax](appendix-a-syntax.md).

## Attributes

Attributes use `#[...]` and sit on the line above a declaration. Three you will meet early: `#[inline]` asks the compiler to inline a small hot function; `#[deprecated("message")]` marks an item as on its way out, so call sites still compile but warn; `#[allow(...)]` silences a specific warning on that declaration, for cases where you have looked and the warning is wrong for this code.

```va
const fmt = @import("fmt")
const io = @import("io")
#[inline]
fn double(x: i32): i32 {
    return x * 2
}

#[deprecated("use double instead")]
fn twice(x: i32): i32 {
    return x * 2
}

#[allow(unused)]
fn handler(code: i32): i32 {
    return 42
}

fn main(): void | io.IoError {
    fmt.println("{}", [double(21)])?
    fmt.println("{}", [twice(21)])?
    fmt.println("{}", [handler(7)])?
    return
}
```

That prints:

```text
42
42
42
```

and the compiler emits this warning on standard error while building it:

```text
warning[W0002]: `twice` is deprecated: use double instead. It still works, but new code should not use it
   --> prog.va:20:24
   |
20 |     fmt.println("{}", [twice(21)])?
   |                        ^^^^^
```

Deprecation is a warning, not an error, so old code keeps building while new code gets steered away. `handler` shows the typical `#[allow(...)]` case: an unused parameter that a signature forces on you. Without the attribute it earns a `W0001` unused warning; with it, the intent is recorded and the build stays quiet. Allow the narrowest thing that covers the case; a broad allow hides the next real warning too.

## Common mistakes

### Forgetting a field

Construction must initialize every field. Leaving one out does not compile, and the diagnostic names the missing field:

```va
struct Point { pub x: i32, pub y: i32 }

fn main(): i32 {
    const p = Point { x: 40 }
    return p.x
}
```

```text
error[E0300]: missing field `y` in record literal
  --> prog.va:4:15
  |
4 |     const p = Point { x: 40 }
  |               ^^^^^^^^^^^^^^^^
```

There is no zero-fill and no default to fall back on. If a field is genuinely optional, its type should say so with `?T` (chapter 7), and construction passes `null` explicitly.

### Mutating through a `const`

Fields mutate only through a `var` binding:

```va
struct Point { pub x: i32, pub y: i32 }

fn main(): i32 {
    const p = Point { x: 40, y: 2 }
    p.x += 1
    return p.x
}
```

```text
error[E0307]: field assignment on immutable binding `p`
  --> prog.va:5:5
  |
5 |     p.x += 1
  |     ^^^^^^^^
```

Change `const` to `var`, or build a new value. Method calls are the current exception, status-noted in the methods section above: a mutating pointer-receiver method on a `const` binding compiles today, so write `var` for a receiver you mutate and do not rely on `const` to stop a method from changing it.

### An unnamed enum payload

Payload fields must be named, in the declaration and at construction:

```va
enum Shape { Circle(f64), Unit }

fn main(): i32 {
    return 0
}
```

```text
error[E0108]: expected `:` after payload field name, found `)`
  --> prog.va:1:24
  |
1 | enum Shape { Circle(f64), Unit }
  |                        ^
```

Write `Circle(radius: f64)` and construct with `Shape.Circle(radius: 1.0)`. The parser read `f64` as a field name and went looking for its type, which is why the error points where it does.

### Using an enum as an integer

Enums are not integers with nicer names, and there is no implicit conversion:

```va
enum Color { Red, Green, Blue }

fn main(): i32 {
    const n: i32 = Color.Green
    return n
}
```

```text
error[E0300]: binding: expected i32, found Color. These are different types and VA does not convert between them automatically
  --> prog.va:4:20
  |
4 |     const n: i32 = Color.Green
  |                    ^^^^^^^^^^^
```

If you truly need the discriminant, convert explicitly with `i32(Color.Green)`, as shown earlier. Most of the time the better fix is to keep the value a `Color` and `switch` on it, so the compiler keeps checking exhaustiveness for you.

### Reading a private field

Worth repeating as a mistake, because it surprises people coming from languages where `pub` on a type exports everything: `pub struct Account` exports the type only. A field without its own `pub` stays private to the module, and reading it elsewhere is error `E0202`, quoted earlier. Export an accessor method instead of widening the field, so the representation can change later without breaking callers. Privacy also covers the representation itself: outside the defining module, safe code cannot build the type by zeroing it, reinterpreting bytes as it, or `@bit_cast` from an integer, and cannot view a value of it as bytes. Those routes need `unsafe`, which asserts the forged value is valid. Inside the defining module they keep working, because that is where the invariant is maintained.

## Summary

- A `struct` is a nominal record: named fields, fixed layout, no constructors, no defaults, every field initialized at construction. Fields are private by default and `pub` is per field.
- Struct values copy and compare field by field. Mutation needs a `var` binding or a pointer.
- A method is a free function whose first parameter is named `self`, usually `self: *T`. Dot syntax is sugar for passing the receiver. No classes, no inheritance, no `impl` blocks, no implicit dynamic dispatch.
- Interfaces are explicit values: a struct of function pointers, constructed by hand. Satisfaction is never implicit.
- An `enum` is a sum type with named payload fields, constructed and matched by name. `switch` over an enum must be exhaustive, equality compares variant and payload, and there is no implicit conversion to integers. `enum(error)` declares an error set for chapter 7.
- Visibility is unmarked by default (module-only for declarations and methods, package-only for fields), and `pub` for sharing beyond that. A package exports only what its entry re-exports.
- Types and values have separate namespaces, so a constructor function may share its type's name.
- Layout is declaration order with natural alignment and padding. Measure with `@size_of`, `@offset_of`, and `@align_of` instead of assuming; see [Type functions and comptime](09-type-functions-and-comptime.md) for the full intrinsic story.
- Attributes are `#[inline]`, `#[deprecated("...")]` (warning `W0002` at call sites), and narrowly scoped `#[allow(...)]`.

## Exercises

1. Define `struct Temperature { pub celsius: f64 }` with methods `fahrenheit(self: *Temperature): f64` and a mutating `warm(self: *Temperature, by: f64): void`. Print both scales before and after warming.
2. Model a traffic light as a tag-only enum and write `fn next(l: Light): Light` using an exhaustive `switch`. Add a fourth variant and watch which switches the compiler flags.
3. Extend the `Shape` example with a `Triangle(base: f64, height: f64)` variant. Update `area`, then deliberately leave one switch un-updated and read the diagnostic.
4. Build a `Sink` that discards messages and one that prefixes them, and pass each to the same `emit` function. Explain, in a comment, where the dispatch decision is made.
5. Declare a struct with fields in a wasteful order, measure it with `@size_of`, reorder the fields, and measure again. Write down the rule you used to choose the second order.
