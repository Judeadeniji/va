# 03 — Values and bindings

**Status:** Working draft. Nothing here is ratified.

## Scope

How names come into existence, what they are allowed to do, and where they stop
existing. Declarations at module scope are covered here; imports and exports are
in [08 Modules](08-modules-and-packages.md).

## Declarations

### D-VAL-1 — Binding forms

**Status: Accepted (2026-12-19).** `const` is a **runtime immutable**
binding by default: its value is stored at run time and cannot be reassigned
(except by shadowing in a nested scope). `comptime const` declares a true
compile‑time constant — its initializer must be computable at compile time,
and it may be used wherever a compile-time value is required (array lengths,
enum backing values, `comptime if`). There is no `val` keyword. Immutable
runtime bindings are bare (`name = expr` or `name: T = expr`); `var` marks
mutable runtime bindings.

```
name: T = expr           // immutable runtime binding, explicit type
name = expr              // immutable runtime binding, type inferred
var name: T = expr       // mutable runtime binding, explicit type
var name = expr          // mutable runtime binding, type inferred
var name: T              // mutable binding, zero-initialized (D-VAL-5)
```

The annotation is `name: Type`, after the colon, as in D-SYN-8 and in
TypeScript and Zig. Every runtime binding is initialized at its point of
declaration, either explicitly, by zero-initialization, or by starting as a
`null` optional (D-VAL-5). `const` is separate and lives in D-VAL-2.

**Disambiguation.** At the start of a block, `name = expr` is a binding when
`name` is not visible in an enclosing scope, and an assignment when it is
visible. Assignment to a bare binding is an error because it is immutable. To
shadow a visible name with an immutable binding, give the annotation:
`name: T = expr`. Same-scope redeclaration is always an error (D-VAL-4).

**Why.** `const` means a value known at compile time. At runtime there is one
keyword, `var`, and it always means mutable; a binding without it cannot be
reassigned. Adding a second runtime-binding keyword for the default case would
be a word to learn and read for no difference in semantics.

**Alternatives.** A `val` keyword alongside `var`: rejected (2026-12-19) as a
second runtime-binding keyword for the immutable default. `let`/`var`
(TypeScript): `let` was removed by D-SYN-5. `let mut` (Rust), `:=` vs `=`
(Go, Odin): rejected because mutability becomes punctuation or two decisions.

### D-VAL-2 — Constants and `comptime const`

**Status: Accepted (2026-12-19).**

A `const` declaration is a **runtime immutable** binding: its value exists at
run time and cannot be reassigned (except by shadowing in a nested scope).
`comptime const` declares a true compile-time constant: its initializer must be
computable at compile time, and it may be used wherever a compile-time value is
required (array lengths, enum backing values, `comptime if`). An explicit
`comptime` expression forces compile-time evaluation where an expression is
needed (D-MET-1). Constants may be declared at module scope and inside functions.

The distinction is enforced by the presence of the `comptime` modifier: plain
`const` is runtime immutable; `comptime const` forces compile-time evaluation
and the value is baked into the binary. Taking the address of a `comptime const`
is valid; taking the address of a plain `const` is an error because its
address is not emitted.

`const` is not a runtime immutable variable. Runtime immutable bindings use
the form in D-VAL-1; mutable bindings use `var`.

**Why.** A constant should be a value the compiler knows, not a runtime
variable with a promise attached. Separating compile-time constants from
runtime bindings makes the cost and availability of the value unambiguous.

**Alternatives.** Treat a `const` whose initializer is not compile-time
computable as a runtime immutable value. Rejected: that makes `const` mean two
different things and blurs a distinction that affects code generation.

**Naming.** No enforced convention. The linter suggests `SCREAMING_CASE` for
module-scope constants and `snake_case` for local ones.

**Open sub-questions.** Are constants allowed to be `str` values, which
requires compile-time string data? (Proposal: yes, string constants live in
read-only data.)

### D-VAL-3 — Scope rules

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Lexical, block-scoped, no hoisting. A name is visible from its
declaration to the end of its block. Module-level declarations are visible
throughout the module regardless of order, with no initialization-order
dependencies.

**Why.** No hoisting means the reader never has to scan upward for a definition.
Order-independence at module scope means file layout is a style choice, not a
semantic one.

**Open sub-questions.** What happens with mutual recursion at module scope?
(Proposal: allowed for functions; module-level `var` initializers may not form
cycles, and a cycle is a compile error.)

### D-VAL-4 — Shadowing

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Shadowing is allowed in an inner scope. Shadowing in the *same*
scope is an error. Shadowing a bare immutable binding with a `var` (or vice
versa) is allowed.

**Why.** Allowing inner shadowing makes `x: T = x + 1` work and keeps closures
convenient. Forbidding same-scope shadowing catches copy-paste bugs like two
`buf = ...` lines in one function body. A bare `name = expr` in an inner scope
is an assignment when `name` is already visible; use an annotation to shadow
with an immutable binding (D-VAL-1).

**Alternatives.** Forbid all shadowing (Go's linter culture). Rejected: it
forces invented names like `x2`, which hide intent.

### D-VAL-5 — Initialization

**Status: Accepted (2026-12-19).**

Every binding and storage location is initialized when it is created. There is
no uninitialized state and no `@undefined()` marker.

- A `var` binding without an initializer is zero-initialized to its type's
  all-zero value: `0`, `false`, zeroed aggregate fields, or `null` for an
  optional. Bare immutable bindings (without `const`) always require an
initializer. `const` (plain) always requires an initializer (the value exists
at run time). `comptime const` always requires a compile-time computable
initializer.
- Zero-initialization is permitted only when the all-zero value is valid for
  the type. A non-nullable pointer, a non-zero enum tag, or another type with
  no valid all-zero value must be initialized explicitly, or declared as an
  optional initialized to `null` and assigned later:
  `var p: ?*T = null`.
- Reading a value while an optional is `null` is checked as an optional, not
  undefined behavior. No path can observe uninitialized bytes.

**Why.** Uninitialized reads are a top-tier source of bugs. Zeroing value types
and representing "not ready yet" as `null` gives every storage location a
defined state without a debug-only poison marker.

**Alternatives.** The earlier `@undefined()` marker was rejected: it reintroduced
uninitialized reads and only made them visible in debug builds. Requiring every
binding to spell out `= 0` was rejected as noisy; zero-initialization is the
defined default for value types.

### D-VAL-6 — Assignment and destructuring

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Assignment is a statement. Compound assignment (`+=`, `<<=`, and
friends) exists. Destructuring is allowed in bare immutable bindings, `var`,
`for`, and function parameters:

```
[a, b] = pair
Point { x, y } = p
```

Destructuring an enum requires a `switch` (see
[04 Control flow](04-control-flow.md)); bare bindings and `var` only destructure
products.

**Why.** Products are total, so destructuring them cannot fail. Sums are
partial, so they need exhaustiveness checking, which belongs to `switch`.

### D-VAL-7 — Module-level state

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Module-level `var` is allowed. Initializers run once, before
`main`, in dependency order. `#[thread_local]` marks a module-level variable as
per-thread.

**Why.** Global state is necessary for allocators, logging, and OS handles, and
pretending otherwise pushes it into worse hiding places.

**Open sub-questions.** Is module-level mutable state discouraged by default
with a lint? (Proposal: warn when a module-level `var` is written from more than
one function, if the compiler can tell.)

## Open questions

- **Q-VAL-1** (Closed 2026-12-19 by D-CTL-6) `defer` is the only cleanup
  mechanism in v0; `errdefer` covers the error-only cleanup case. Destructors
  are deferred and may be added later for user types. A binding that owns a
  resource must register cleanup explicitly:

  ```nyx
  f = fs.open(path)?
  defer f.close()
  ```
- **Q-VAL-2** (Closed 2026-12-20 by D-VAL-8) Are bindings allowed to be pattern-matched in bare bindings and
  `var`, or is that `switch` only? (Proposal: products bare/`var`, sums in
  `switch`.)
- **Q-VAL-3** (Closed 2026-12-19 by D-VAL-5) There is no uninitialized storage.
  Every binding is zero-initialized or starts as an optional `null`; types with
  no valid all-zero value require an explicit initializer.
- **Q-VAL-4** (Closed 2026-12-20 by D-VAL-9) Does Nyx have `static`-style
  persistent storage inside functions? No — only compile-time `const`
  declarations are allowed inside functions; persistent mutable state is
  explicit at module scope.
- **Q-VAL-5** (Closed 2026-12-19 by D-VAL-1) No `val` keyword: immutable runtime
  bindings are bare (`name = expr`), mutable bindings use `var`, and `const` is
  compile-time only.

## Cross-references

- `defer` and `switch` are in [04 Control flow](04-control-flow.md).
- Destructors, if any, would live in [07 Memory](07-memory.md).
- Module-level visibility is in [08 Modules](08-modules-and-packages.md).
