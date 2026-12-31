# 02 — Types

**Status:** Working draft. The TypeScript lineage below is settled; individual
decisions are not.

## Inheritance

The type system is TypeScript's, minus generics, plus the parts a systems
language cannot do without.

### Adopted from TypeScript

| Feature | Form in VA |
| --- | --- |
| Right-hand type annotations | `count: u32`, `fn f(x: i32): i32` |
| Type aliases | `type Id = u64` |
| Named record types | `struct Point { ... }` |
| Optional fields | `name?: str` |
| Union types | `"red" \| "green"`, `i32 \| null` |
| Literal types | `"red"`, `42`, `true` used as types |
| Nominal assignability by default | same declared type, or an alias of it |
| No classes, no inheritance | composition only |

### Not adopted

| Feature | Why not |
| --- | --- |
| Generics | Deferred by decision; see D-TYP-21. |
| `any`, `unknown` | A type that disables checking is a hole. `*anyopaque` plus explicit unions covers the real cases. |
| `keyof`, mapped types, conditional types, template literal types | Type-level programming is a second language with its own semantics to specify. |
| Separate nominal interfaces / traits (Go, Rust) | Interfaces are unified with structs and records (D-VIS-7), not a parallel hierarchy; interfaces are nominal vtable structs, satisfaction is explicit (D-TYP-19). |
| Declaration merging | Two declarations of one name is a bug, not a feature. |
| Classes | Structs plus free functions. Methods are a calling convention, not a type. |
| Numeric enums | VA enums are real sum types and do not convert to integers implicitly. |

### Added from Zig, C, and Go

| Feature | Why TypeScript does not have it |
| --- | --- |
| Sized integers (`i8`..`u64`, `f32`, `f64`) | JavaScript has one number type; we need width and signedness. |
| Pointers, slices, arrays | Memory is explicit and typed. |
| Layout control (`#[align]`, `#[packed]`, `#[c]`) | FFI, hardware registers, wire formats. |
| Explicit allocators | No garbage collector. |
| Go-style conversion `T(x)` | Explicit casts are written `u8(x)` (D-TYP-12), following Go rather than `as`. |

## Primitives

### D-TYP-1 — Sized integers only

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `i8 i16 i32 i64`, `u8 u16 u32 u64`, plus `usize`/`isize` for
pointer-sized values. There is no `int` and no `number`. Integer literals have
type `i32` unless inferred otherwise.

**Amendment.** To uphold "no target-dependent rules in the type checker"
(D-CMP-5), `usize` and `isize` are treated as distinct integer types rather
than silently aliasing them to `u64`/`i64` on 64-bit hosts—otherwise code that
typechecks locally will break when targeting 32-bit architectures later.

**Why.** An `int` whose width changes per platform is a source of silent
truncation and ABI surprises. Naming the width at every boundary makes the cost
visible.

**Open sub-questions.** `i128`/`u128`? Proposal: not in v0. They complicate
literals, formatting, and codegen for a small audience.

### D-TYP-2 — Floats

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `f32` and `f64`. No `f16`/`f128` in v0. Float
literals default to `f64`, but contextual inference may make an untyped float
literal infer `f32` when the expected type is already known and the literal
fits without loss; if the expected type is not known, the literal defaults to
`f64`.

No implicit conversions between integer and float types, in either
direction.

**Why.** Implicit int-to-float is lossy above 2^53; implicit float-to-int
truncates. Both should require an explicit cast.

**Amendments.**
1. Explicit float-to-int conversion semantics are distinct and named:
   - Saturating / clamped conversion (e.g., clamping to T::MIN..=T::MAX) for
     UI, audio, and signal processing.
   - Checked (Option/Result) conversion for parsing and untrusted inputs.
   - Explicitly truncating / unchecked conversion only when explicitly
     opted in, and trapping on out-of-range values (since undefined does not
     exist).
2. f64 → f32 narrowing requires an explicit conversion, like integer↔float
   conversions.
3. v0 edge-case semantics are specified: operations that produce NaN (e.g.,
   0.0 / 0.0, sqrt(-1.0)) must trap, return Option/Result, or be disallowed.
   ±Inf is permitted; -0.0 is preserved. How ±Inf and -0.0 behave in
   float-to-int conversions is specified.
4. Floating-point contract (2026-12-30, for the libm port): `f32` is IEEE 754
   binary32 and `f64` is binary64, round-to-nearest ties-to-even, intermediate
   results rounded to the declared type. Ordinary arithmetic is never fused
   (no implicit FMA contraction), reassociated, or approximated: the compiler
   emits no fast-math flags and `verify_ub_free` rejects every flag token.
   Signed zero, infinities, NaN, and subnormals (gradual underflow) are
   preserved; flush-to-zero environments are outside the contract. There is
   no dynamic rounding mode, no observable floating-point exception flags,
   and no errno from `math`. Compile-time float evaluation agrees bit for
   bit with runtime evaluation. NaN payload bits are promised only where an
   implementation constructs or transports the pattern explicitly.

### D-TYP-3 — Bool only

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `bool` with exactly `true` and `false`, one byte in
memory, no implicit conversion to or from integers.

**Why.** Having a distinct boolean type avoids the confusion of integer-to-bool
coercion common in C/C++ and clarifies intent. No implicit conversion to or
from integers is a deliberate choice: conversion must be explicit (`bool(x)`).

**Note on `char`.** The `char` type is reserved for C interop and will be
addressed in [11 Systems access](11-systems-access.md) (D-SYS-*).

### D-TYP-4 — Structs are record declarations

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).**

```
struct Point {
    x: f64
    y: f64
}

fn len(self: *Point): f64 {
    return math.sqrt(self.x * self.x + self.y * self.y)
}
```

A `struct` declaration names a **nominal** record type and fixes its layout:
fields in declaration order, natural alignment, no padding reordering. Fields
are separated by newlines, or by commas when written on one line. There is
no inheritance, no embedding, no virtual dispatch, and no constructors. A
struct is a layout plus a nominal name; behaviour lives in free functions
whose first parameter is `self`. Two structs with identical fields are
different types (D-TYP-13).

**Amendments.**
1. Layout is deterministic per compilation (not necessarily C/repr‑compatible
   byte offsets or field ordering). For C ABI interop, DMA buffers, or wire
   formats, make the layout representation explicit (e.g., an attribute or
   modifier).
2. Copy semantics are field‑wise: a struct is implicitly copyable only when
   all its fields are copyable; otherwise it is move‑only.
3. All fields must be initialized at construction; fields are public by
   default (private requires an explicit qualifier).
4. A struct cannot contain itself directly by value (infinite size);
   recursive types must use an explicit indirection (e.g., a reference,
   box, or slice) so cycles are rejected cleanly.

**Why.** The name gives you a place to hang documentation and methods; the layout is deterministic per compilation (natural alignment, fields in declaration order). For C ABI interop, an explicit layout attribute is required; otherwise the layout guarantee is what TypeScript cannot offer and a systems language must.
Nominal identity keeps values of structurally identical types from being mixed
by accident; aliases provide short names without creating a new identity.

**Alternatives.** Classes with methods and inheritance (TypeScript, Java).
Rejected: vtable layout, method resolution, and initialization order are
three design problems bought for a feature most systems code does not use.

**Open sub-questions.** Can a struct be declared `#[c]` to adopt the platform C
layout? (Proposal: yes; see [11 Systems access](11-systems-access.md).)

### D-TYP-19 — Interfaces as vtable structs (Option B)

**Status: Accepted (2026-12-19).** Interfaces are ordinary nominal structs whose fields are function pointers. A type satisfies an interface by explicitly constructing an interface value with matching function pointers:

```va
struct Writer {
    write: fn(self: *Writer, bytes: []u8): usize | error
}
```

Satisfaction is explicit: a type implements the interface by providing a function that matches the signature and constructing a value of the interface type with that function as its field.

**Why.** This keeps interfaces consistent with nominal typing (D-TYP-13). A nominal type satisfies an interface only when an explicit construction is performed; there is no hidden structural matching. The model is identical to how Zig and other systems languages express vtables, and it aligns with the `Writer` example in `09-standard-library.md`.

**Alternatives.**  
- **TS‑style structural interfaces** (`interface Name { … }` with implicit satisfaction): rejected because it violates nominal typing and introduces hidden control flow.  
- **Rust‑style `impl` blocks** with separate trait declarations: rejected for v0 as it adds a parallel type hierarchy and coherence rules, contradicting D‑VIS-7.  
- **Go‑style implicit satisfaction**: rejected for the same nominality reasons.

**Why.** Keeping interfaces as nominal structs maintains the language’s core design goals: explicitness, low overhead, and no hidden control flow. The cost is a small adapter function per type, which is visible at the call site and easy to maintain.

**Alternatives.** None that satisfy the design goals without violating nominal typing.


### D-TYP-13 — Assignability is nominal

**Status: Accepted (2026-12-19).**

Two values are assignable when they have the **same nominal type**. Every
`struct` and `enum` declaration creates a distinct nominal type. The shape does
not make two declared types compatible:

```
struct P2 { x: i32, y: i32 }
struct Vec2 { x: i32, y: i32 }

fn takes(v: Vec2): i32 { return v.x }

const p: P2 = { x: 1, y: 2 }
takes(p)          // error: P2 is not Vec2, despite identical fields

type SameAsP2 = P2
fn takes_alias(v: SameAsP2): i32 { return v.x }
takes_alias(p)    // legal: an alias is the same type
```

Rules:

- `struct` and `enum` declarations introduce nominal types. Two declarations
  with identical fields or variants are still different types.
- `type A = B` is a transparent alias (D-TYP-11). It does not create a new
  type; `A` and `B` are interchangeable because they are the same type.
- Field order still determines layout inside a declared struct. Nominal
  identity is stronger than shape; there is no implicit structural conversion
  between named types.
- Interfaces are nominal vtable structs; satisfaction is explicit construction
  (D-TYP-19). Q-TYP-10 is closed.

**Why.** Nominal typing prevents accidental mixing of values whose
representations happen to match — units, identifiers, indices, and wire
records are the common cases. Type aliases still allow a second readable name
without creating a new type.

**Alternatives.** Structural typing (TypeScript): two records with the same fields are interchangeable. Rejected in favour of nominal by default. One possible opt-in is a structural interface requirement; that is part of D-TYP-19.

### D-TYP-14 — Anonymous record types and literals

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** A record type can be written inline anywhere a type is expected:

```
fn area(r: { w: f64, h: f64 }): f64 {
    return r.w * r.h
}
```

Record literals use the same brace syntax (no prefix); a record literal is
recognized in expression context, while a block is a statement.

```
const r = { w: 3.0, h: 4.0 }
area(r)
```

**Why.** Inline record types describe a record shape where it is used, without
requiring a named declaration. With nominal types as the default (D-TYP-13),
whether a declared struct may be passed where an inline record type is expected
is settled by D-TYP-19 (interfaces as nominal vtable structs; anonymous records
do not convert to declared types).

**Amendment.** No `.` prefix for record literals; TypeScript and Go style.
The block/record disambiguation is contextual (expression vs statement).

**Alternatives.** `{ w: 3.0 }` with parser lookahead; a `new` keyword.

### D-TYP-15 — Optional fields

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `name?: T` is sugar for `name: ?T`, defaulting to `null`:

```
struct Config {
    path: str
    retries?: u32
}
```

Reading `cfg.retries` yields `?u32`; the field is absent from the value's
initializer unless written.

**Why.** Optional properties are one of TypeScript's best ergonomics, and they
map cleanly onto the optional type that already exists for pointers.

**Open sub-questions.** Does an absent optional field occupy space in the
struct? (Proposal: yes, as the optional's tag; `?u32` is 8 bytes. A packed
optional encoding is a later optimization.)

### D-TYP-16 — Unions

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** A union type is written with `|`, following TypeScript. There is no `union` keyword (D-SYN-5):

```
type Color = "red" | "green" | "blue"
type MaybeCount = u32 | null
```

**Rules**
* **Equivalence with `?T` optionals (D-TYP-8):** `T | null` and `?T` denote the same optional type; `?*T` and `*T | null` are identical, while `*T` remains strictly non‑nullable.
* **Tag representation:** A union of literal types, tag‑only enums, and `null` is represented as a tag. Duplicate or overlapping members (e.g., `u8 | u32` or repeated literals) are rejected at compile time.
* **General record/payload unions:** Unions of records or payload enums are directed to a declared enum (Q‑TYP‑12 closed).
* **Error unions:** `T | error` and `T | ErrorEnum` are separate built‑in tagged error unions with their own layout and `?` handling (D‑ERR‑7, D‑ERR‑8); `error` is a built‑in first‑class universal error type.
* **Narrowing:** `switch` and `if (x)` on optionals narrow; error unions narrow with `@is_error(x)` and `switch` (D‑ERR‑3).
* **Assignment:** Assignment to a union member is checked against the member types.

**Amendments.**
1. **Equivalence with `?T`:** `T | null` and `?T` denote the same optional type; `?*T` and `*T | null` are identical, while `*T` remains strictly non‑nullable.
2. **Tag representation:** A union of literal types, tag‑only enums, and `null` is represented as a tag. Duplicate or overlapping members are rejected at compile time.
3. **General unions:** Unions of records or payload enums are directed to a declared enum (Q‑TYP‑12 closed). `|` unions of literals or tag-only enums narrow like enum `switch`.
4. **Error unions:** `T | error` and `T | ErrorEnum` are separate built‑in tagged error unions with their own layout and `?` handling (D‑ERR‑7, D‑ERR‑8); `error` is a built‑in first‑class universal error type.
5. **Narrowing:** `switch` and `if (x)` on optionals narrow; error unions narrow with `@is_error(x)` and `switch` (D‑ERR‑3).
6. **Cross‑reference:** When a `|` union contains literal types or tag‑only enums, narrowing via `switch` or `if (x)` follows the same exhaustiveness rules as enum `switch`; however, mixing `|` unions with enum matching in the same function requires explicit exhaustiveness checks to avoid divergent narrowing.

**Why.** `|` provides lightweight tagged unions for literals, enums, and optionals without re‑introducing C‑style overlapping storage or general structural union bloat, while keeping error unions ergonomic and distinct.

### D-TYP-17 — Literal types

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Integer, string, and boolean literals are types. A literal type
is a subtype of its base type:

```
const mode: "fast" | "safe" = "fast"
```

**Amendments.**
1. Widening on mutable bindings: `const mode = "fast"` keeps the literal type
   `"fast"`; `var mode = "fast"` widens to `str` by default (unless explicitly
   annotated).
2. Float literals are not literal types in v0—floating-point rounding,
   representation differences, and `-0.0` make them poor discriminants.
3. Integer literal types carry sign/range bounds against the target integer
   type (rejecting `-1` in a `1 | 2` or `u8` context rather than acting as
   loose untyped numbers).
4. Cross-reference switch exhaustiveness: switch over a literal union is
   checked for exhaustiveness per D-TYP-16.

**Why.** It is the mechanism that makes unions useful without generics, and it
costs almost nothing: the literal's value is known at compile time.

**Open sub-questions.** Do integer literal types participate in arithmetic
(`1 + 1` as type `2`)? (Proposal: no; literal types are for tags and
configuration, not dependent typing.)

## Sum types

### D-TYP-5 — Enums and untagged-union status

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Enums are the declared sum type:

- `enum` — tag-only by default, with an explicit backing integer if requested:
  `enum Color : u8 { Red, Green }`. Not implicitly convertible to integers.
  Discriminants auto-increment from 0; explicit discriminants are allowed
  (e.g. `Red = 1`). Backing values that are out of range for the declared
  integer type are a compile error. Tag-only enums have a deterministic layout
  whose size equals the backing integer type's size.

- `enum` with payloads — the sum type:
  `enum Shape { Circle(radius: f64), Rect(w: f64, h: f64) }`.

  Payload enums have a guaranteed layout consisting of a discriminant tag
  (one byte, enough for the number of variants) followed by the payload
  data in declaration order. The layout is deterministic per compilation;
  for C ABI interop use `#[c]` layout attribute (see D-TYP-4).

TypeScript-style unions are in D-TYP-16 and use `|`, not a keyword. The old
untagged `union` declaration was removed by D-SYN-5; C-style overlapping
storage is not a surface type in v0 (Q-TYP-12 closed).

**Why.** Payload enums give sum types with a guaranteed layout (discriminant
+ payload) and `switch` provides exhaustive narrowing. Tagged unions follow
the TypeScript `|` shape; untagged overlap is deferred because its safety and
FFI story is separate.

**Amendments.**
1. Guaranteed layout: tag-only enums with `: u8` have a one-byte discriminant;
   payload enums have a discriminant tag plus the payload fields in declaration
   order. The size equals the backing integer size (or compiler-chosen size).
   For C-compatible layout, apply `#[c]` attribute (see D-TYP-4).
2. Discriminant rules: auto-increment from 0; explicit discriminants allowed;
   out-of-range values are a compile error.
3. Switch exhaustiveness: `switch` on an enum must cover all variants;
   exhaustive matching is required (no silent fallthrough). Payload access in
   a match arm borrows the payload; copy/move semantics follow the field-wise
   rules of D-TYP-4.
4. Cross-reference to D-TYP-16 (`|` unions): `|` unions that contain
   literal types or tag-only enums are represented as a runtime tag and
   narrow similarly to enum `switch`; however, `|` unions of records or
   payload enums are directed to a declared enum for layout. Mixing `|`
   unions and enum `switch` narrowing should use the same exhaustiveness
   check; divergent narrowing rules are a compile error when both appear
   in the same function.

**Alternatives.** TypeScript's discriminated unions over object literals. VA
could express `Shape` that way, but the representation would not be guaranteed;
a declared enum fixes the layout. C-style untagged unions remain an FFI
question.

### D-TYP-18 — No `any`, no `unknown`

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** There is no top type that disables checking. The escape hatches
are `*anyopaque` (a pointer with no type information, requiring a cast to use)
and explicit unions. `@type_info(T)` exists at compile time for reflection, not as
a runtime type.

**Why.** `any` is the single feature that most undermines TypeScript's value in
large codebases. A systems language has a better answer: untyped memory is a
pointer, and the cast is visible.

## Sequences, text, and pointers

### D-TYP-6 — Arrays, slices, many-pointers

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).**

| Type | Meaning | Typical size |
| --- | --- | --- |
| `[N]T` | value array of N elements | `N * sizeof(T)` |
| `[]T` | slice: pointer + length | 2 words |
| `[*]T` | many-pointer, no length, arithmetic allowed | 1 word |
| `*T` | single pointer, no arithmetic | 1 word |

The "size" column is a descriptive layout note per compilation, not a fixed ABI guarantee: pointer and length widths depend on the target architecture.

Array length `N` is a compile-time constant and must be 0 or more. There is no fixed element-count limit: an array type is rejected only when its total size, `N` times the element stride, exceeds the maximum object size, `isize` max bytes for the target pointer width (decision 0082). Nested arrays multiply through the same bound.

Mutability is governed by binding rules (`var`/`const`), not by a `const` type parameter. A slice view does not elevate an immutable `[N]T` to mutable; writing through a slice requires mutable access at the binding level.

`[N]T` coerces to `[]T` only while the backing storage remains live (see [16 Safety](16-safety.md)); a slice must not outlive its backing storage, and dangling slices are rejected by scope/escape analysis in v0.

`[]T` converts to `[*]T` only via explicit conversion, and `[*]T` arithmetic is restricted to `unsafe` blocks or FFI contexts where unchecked arithmetic is permitted. Pointer arithmetic on `*T` is simply not available.

**Why.** Four distinct types with four distinct capabilities make the unsafe ones opt-in. Pointer arithmetic on `*T` is the most common source of buffer bugs and is simply not available.

**Note on syntax (amended 2026-12-20).** VA uses brackets throughout: `[]T` for slices, `[N]T` for arrays, and `[A, B]` for tuples (D-TYP-10); there is no separate tuple syntax. Literals use the same bracket form (`[1, 2, 3]` for an array of known size, `[7, 3]` for a tuple), resolved by the expected type.

### D-TYP-7 — Strings

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `str` is an immutable UTF-8 slice: pointer plus
byte length, no terminator, not NUL-terminated. `cstr` is a separate type for
NUL-terminated C strings. A growable `String` lives in the standard library,
not in the language.

**Amendments.**
1. UTF-8 validity boundary: compile-time string literals are guaranteed valid
   UTF-8. Validation/fallible conversion happens at I/O, network, or byte-slice
   boundaries (e.g. `str::from_bytes(b: []u8): str | error`). `str` does not
   silently carry invalid UTF-8 from untrusted inputs or FFI.
2. Indexing and slicing: integer indexing on `str` is byte-offset based (not
   code-point based). Slicing between bytes of a multi-byte code point is
   possible but the resulting slice is invalid UTF-8 unless re-validated;
   helpers for code-point iteration are provided. Slice liveness follows
   D-TYP-6 and [16 Safety](16-safety.md): a `str` must not outlive its backing
   storage.
3. `cstr` safety invariants: `cstr` guarantees a trailing NUL and no interior
   NULs on construction. Its lifetime/ownership across FFI boundaries is the
   caller's responsibility (non-RAII); dangling `cstr` pointers are the
   programmer's concern.
4. `String` → `str` coercion: a stdlib `String` yields a `str` view; mutations
   to `String` can invalidate or alias active `str` slices — active slices hold
   no ownership.

**Why.** NUL-terminated strings cannot contain NUL, cannot be sliced without
copying, and require a scan for length. A length-carrying slice is strictly
better as the default; C strings become an FFI concern.

### D-TYP-8 — Pointers and nullability

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Pointers are non-nullable. Nullability is expressed
with optionals: `?*T`, `?[*]T`. There is no implicit null pointer, no `NULL`,
and no `nil`.

**Amendments.**
1. `?*T` representation: for pointer-like types, the absent case is the null
   value (zero bit), with no extra tag or size cost. This matches the
   pointer-like rule of D-TYP-9; it is not a general `Option<*T>`. FFI and
   layout rules do not diverge: `?*T` occupies the same size as `*T`.
2. No unwrap-by-default: `?*T` cannot be dereferenced without an explicit
   presence check (e.g. `if (x)` or `match x`). The explicit unwrap `x.?`
   panics if absent (consistent with the panic-based safety model; no undefined
   behavior).
3. Optional slices and strings follow the general `?T` rules (D-TYP-9): `?[]T`
   and `?str` use a tag for absence (there is no null slice value).
4. FFI boundary: C APIs may return `NULL` (or 0 pointers). FFI signatures
   must explicitly convert a null return to a null optional (`?*T`) rather
   than letting a raw null slip into `*T`.

**Why.** Nullability in the type is the one place where a small amount of type
system work prevents a large class of crashes.

### D-TYP-9 — Optionals

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `?T` is a value that is either absent or a `T`. For pointer-like
`T` the absent case is the null bit (no size cost); for other types it is a
tag.

```
const x: ?i32 = null
const y = x || 0
if (x) |v| { ... } else { ... }
x.?          // assert present, panics if absent
```

**Why.** A single optional type covers nullable pointers, missing lookups, and
partial functions, so the language does not need a separate null-pointer
concept.

**Amendments.** Per user preference for symbols over words: `||` replaces
the `orelse` keyword for the elvis-like alternative (e.g. `x || 0`), and
`orelse` was removed from the frozen keyword list (see [01 Syntax and grammar](01-syntax-and-grammar.md)).

**Open sub-questions.** Is `?T` just sugar for `T | null`? (Proposal: yes,
semantically; `?T` is the preferred spelling for the common case, and the
compiler treats them identically.)

### D-TYP-10 — Tuples

**Status: Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Anonymous products share the array bracket
syntax:
- Type syntax: `[i32, str]`, literal `[7, "a"]`, destructuring `const [a, b] = pair`.
- The expected type decides whether a bracket literal is an array (`[N]T`) or
  a tuple; without an expected type, `[7, "a"]` defaults to a tuple literal.
  A single-element bracket `[x]` is treated as a 1-tuple (not `[]T`), since
  `[]T` requires a size annotation and `void` is a separate unit type.
- Access by index: `.0`, `.1`; `.k` with `k` out of bounds is a compile-time
  error.
- Destructuring in `const`/`var` bindings and function parameters; a bare pattern (`[a, b] = pair`) only reassigns existing `var` names.
- Tuples are values, not references; they have no methods and cannot be extended.
- Copyability follows element copyability: all fields must be copyable for
  the tuple to be copyable; otherwise the binding is move-only.
- `const [a, b] = pair` cannot outlive or alias invalidated backing storage; the
  destructured values are copied/moved as appropriate at the bind point.

**Why.** Tuples carry multiple return values without forcing a named struct for
every two-value function. They are deliberately minimal so that named structs
remain the right choice for anything with meaning.

## Names and conversions

### D-TYP-11 — Type aliases

**Status: Accepted (2026-12-19).**

`type` declarations are transparent aliases and are erased:

```
type Meters = f64
type Point = { x: f64, y: f64 }
type P2Alias = P2
```

An alias does not create a nominal type (D-TYP-13): `P2Alias` and `P2` are the
same type, and `Meters` is interchangeable with `f64`. If a distinct nominal
type is wanted, declare a `struct` or `enum`; a single-field struct such as
`struct UserId { raw: u64 }` is the nominal wrapper (Q-TYP-11 closed).

**Why.** Transparent aliases name a type without changing compatibility, which
costs nothing at runtime. Nominal wrappers come from declarations instead of a
separate keyword.

### D-TYP-12 — Casting rules

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** No implicit numeric conversions, including widening. The only
implicit conversions are:

- `[N]T` → `[]T`
- `T` → `?T`
- `*T` → `?*T`

Aliases are the same type and need no conversion. Named types are nominal
(D-TYP-13), so there is no implicit conversion between different record types.

All other conversions are explicit. Conversion syntax follows Go: the target
type followed by the value in parentheses, `T(x)`. There is no `as` keyword
(D-SYN-5).

| Form | Meaning |
| --- | --- |
| `u8(x)`, `f64(n)` | numeric conversion, checked at runtime in safe modes |
| `@int_cast(x)` | integer to integer, panics on out-of-range |
| `@truncate(x)` | integer to narrower integer, wraps |
| `@bit_cast(x)` | reinterpret bits, same size only |
| `@ptr_cast(x)` | pointer to pointer, requires `unsafe` |

**Why.** Implicit widening looks harmless but makes inference ambiguous later
and makes `u8` arithmetic surprising. Go's `T(x)` conversion is familiar and
puts the target type where the value is being turned into; explicit casts are
one call-like form and make the loss visible.

**Open sub-questions.** Does `T(x)` cover pointer casts too, or is every pointer
conversion an intrinsic? (Proposal: `T(x)` for numbers only; pointers always
through `@ptr_cast(x)`, so a grep finds them.) Does conversion syntax need
disambiguating from calls when a type and function share a name? (Closed 2026-12-19, Q-TYP-13: separate type/value namespaces.)

## Generics

### D-TYP-21 — No generics in v0

**Status: Accepted (2026-12-19).**

Amended 2026-12-21: see D-TYP-22 (schedule and direction).

The language has no type parameters, no generic functions, and no
generic types. Container types in the standard library are concrete (see
[09 Standard library](09-standard-library.md)); algorithms are written per type
or over byte views.

`<` and `>` remain comparison operators and are never part of a type. If
generics arrive later, they use `comptime` type parameters (see Q-TYP-1,
closed), not dedicated `[T]`/`<T>` syntax. Only the final surface details
would need a new decision.

**Why.** Generics are the largest single feature a type system can have. They
change inference, error messages, monomorphization, debug info, and the
standard library. Shipping a language without them and adding them later is
possible; shipping them badly is not recoverable.

**The cost, stated plainly.** `sort` cannot be written once. `Vec` cannot hold
`T`. Every container is either concrete or byte-oriented. This is a real
ergonomic loss, accepted deliberately for v0.

**Alternatives.** Compile-time type parameters (Zig's `comptime T: type`), which
would make generics a library pattern rather than a language feature. This is
the most likely path when the question reopens, and it is why `comptime` is in
the language now.

### D-TYP-22 — Generics via `comptime` type parameters

**Status: Accepted (user-ratified 2026-12-21) for the direction only.**

The direction for generics is `comptime` type parameters (Q-TYP-1), not
dedicated `[T]`/`<T>` syntax. This decision settles only that direction and the
schedule below; detailed syntax and semantics are deliberately left to later
decisions.

v0 ships without user-defined generics and with compiler or std built-in
containers (see D-STD-2 and Q-TYP-14). The `comptime` evaluator needed to
instantiate generics is a pre-1.0 milestone, not part of v0.

**Pillar check.**

- **Pillar 1 (cost visible at the call site).** Each instantiation is
  attributable to its call site; code size and compile time are reportable
  rather than hidden.
- **Pillar 2 (no hidden control flow).** Instantiating a generic is explicit at
  the call site; there is no implicit inference or hidden runtime dispatch.
- **Pillar 4 (error quality).** A failed instantiation points at the call site
  and explains the unmet requirement, with the generic body as supporting
  context.

## Open questions

- **Q-TYP-1** (Closed 2026-12-19) When generics arrive, they use `comptime`
  type parameters (D-MET-1 mechanism), not dedicated `[T]`/`<T>` syntax. This
  is a direction record only: no generics exist in v0 (D-TYP-21), and final
  surface details stay for a future decision.
  Amended 2026-12-21: see D-TYP-22 (schedule and direction).
- **Q-TYP-2** (Closed 2026-12-19; amended 2026-12-19 by inference clarification) Unit type is `void`, and `void` is also a unit value, so `return void` is allowed. Never type is `never` (matching TypeScript/JavaScript); `never` is the type of `return`, `panic`, `unreachable`, and calls to never‑returning functions. The type of `return` in expression position is `never`. The compiler **may infer types including return types**; a return type is inferred from the function's explicit `return` expressions only, and a function with no `return` expressions is `void` (D-CTL-5, amended 2026-12-29). Explicit annotations are recommended (linter suggests them) but not required syntactically.
- **Q-TYP-3** (Closed 2026-12-19) Local inference only: variable bindings may infer from their initializer (`const count = 42` gives `i32`), function return types may be inferred locally from explicit `return` expressions only, but **function parameters must be annotated** and there is **no inference across function boundaries**. Callers match declared parameter types exactly; changing one function's implementation never changes another function's inferred types.
- **Q-TYP-4** (Closed 2026-12-19) Slices (`[]T`) and arrays (`[N]T`) are
  distinct types. Array size `N` is part of the type and arrays pass by value;
  slices are pointer+length fat pointers and pass cheaply. Array→slice is an
  implicit coercion; slice→array requires a checked cast (`[N]T(slc)` panics
  on length mismatch).
- **Q-TYP-5** (Closed 2026-12-19) `str` is a **builtin** type: the immutable
  UTF-8 slice. It is not a library struct over `[]u8`. String literals have
  type `str` and work before any `std` import. `String` (the growable form) lives
  in `std.text` as described in [09 Standard library](09-standard-library.md) D-STD-3.
- **Q-TYP-6** (Closed 2026-12-19) Optional fields and `?T` share representation: `?T` is sugar for `T | null`. Optional fields occupy space (the tag) in structs, with the same tag-based encoding as `?T`. No separate packed encoding is used.
- **Q-TYP-7** (Closed 2026-12-19) Function types are invariant; there are no variance rules (no parameter contravariance, no return covariance). Assignability requires exact match of parameter and return types.
- **Q-TYP-8** (Closed 2026-12-19) `T | null` is allowed as an alternative spelling of `?T`; `?T` is the preferred spelling.
- **Q-TYP-9** (Closed 2026-12-19) Literal types are not allowed as struct field types; use an `enum` declaration instead.
- **Q-TYP-10** (Closed 2026-12-19) Interfaces are nominal vtable structs; a type
  satisfies an interface by explicit construction of an interface value (see
  D-TYP-19). Q-TYP-10 is closed.
- **Q-TYP-11** (Closed 2026-12-19 by D-TYP-13) Nominal wrappers: declared types
  are nominal by default, so `struct UserId { raw: u64 }` is the wrapper; no
  `distinct` keyword or attribute is needed.
- **Q-TYP-12** (Closed 2026-12-19) Unions of records or payload enums are not allowed as TypeScript-style discriminated unions in v0; those cases are directed to a declared `enum`. Only unions of literal types, tag-only enums, and `null` are supported (D-TYP-16). Error unions `T | error` and `T | ErrorEnum` are a separate built-in form (D-ERR-7, D-ERR-8), not general unions.
- **Q-TYP-13** (Closed 2026-12-19) Conversion position has separate type and value namespaces: `T(x)` is always parsed as a conversion when `T` resolves to a type, even if a value with the same name exists in scope. To call a value that shadows a type name, bind it first (`const f = my_fn`) then call `f(x)`.
- **Q-TYP-14** (Proposed 2026-12-21) Which containers are built in for v0
  (slices, optionals, list, map)? (Proposal: slices and optionals are compiler
  built-ins; growable `list` and `map` are std library containers, concrete in
  v0 per D-STD-2 rather than compiler magic.)
- **Q-TYP-15** (Proposed 2026-12-21) How are failed instantiations reported, so
  errors point at the call site and not inside the generic body (Pillar 4)?
  (Proposal: the primary diagnostic points at the call site that supplied the
  failing type argument, with the instantiation chain and the generic body shown
  only as secondary notes.)
- **Q-TYP-16** (Proposed 2026-12-21) Can an interface (D-TYP-19) constrain
  `comptime T`, or is it duck-typed? (Proposal: constraints are explicit;
  `comptime T` may be constrained by a D-TYP-19 interface, and undeclared duck
  typing is rejected so requirements are visible before instantiation.)
- **Q-TYP-17** (Proposed 2026-12-21) How is code-size and compile-time cost of
  instantiation made visible (Pillar 1)? (Proposal: every instantiation is
  attributed to its call site in build reports covering code size and compile
  time, with an optional lint for runaway monomorphization.)
- **Q-TYP-18** (Proposed 2026-12-21) How much of D-MET-1 to D-MET-3 does the
  evaluator need? (Proposal: only D-MET-1's `comptime` evaluation and the
  compile-time intrinsics from D-MET-3 needed for type parameters and
  reflection; D-MET-2 remains the v0 baseline, with no syntactic macro system
  or runtime reflection added.)

## Cross-references

- Declaration syntax: [01 Syntax](01-syntax-and-grammar.md).
- Casting interacts with [16 Safety](16-safety.md) and
  [12 Compilation](12-compilation.md).
- Layout attributes interact with [11 Systems access](11-systems-access.md).
- Concrete containers: [09 Standard library](09-standard-library.md).
- `comptime`: [13 Metaprogramming](13-metaprogramming.md).
