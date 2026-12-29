# 03 — Values and bindings

**Status:** Working draft. Nothing here is ratified.

## Scope

How names come into existence, what they are allowed to do, and where they stop
existing. Declarations at module scope are covered here; imports and exports are
in [08 Modules](08-modules-and-packages.md).

## Declarations

### D-VAL-1 — Binding forms

**Status: Accepted (2026-12-19); amended 2026-12-29 by user ruling (see
docs/decisions/0069).** `const` is a **runtime immutable** binding: its value
is stored at run time and cannot be reassigned (except by shadowing in a
nested scope). `comptime const` declares a true compile-time constant — its
initializer must be computable at compile time, and it may be used wherever a
compile-time value is required (array lengths, enum backing values,
`comptime if`). `var` marks mutable runtime bindings. A bare `name = expr`
only reassigns an existing `var`; it never declares. There is no `val`
keyword.

```
const name: T = expr     // immutable runtime binding, explicit type
const name = expr        // immutable runtime binding, type inferred
comptime const name = expr // compile-time constant
var name: T = expr       // mutable runtime binding, explicit type
var name = expr          // mutable runtime binding, type inferred
var name: T              // mutable binding, zero-initialized (D-VAL-5)
name = expr              // reassignment; name must already be a var
_ = expr                 // explicit discard; binds nothing
```

The annotation is `name: Type`, after the colon, as in D-SYN-8 and in
TypeScript and Zig. Every runtime binding is initialized at its point of
declaration, either explicitly, by zero-initialization, or by starting as a
`null` optional (D-VAL-5).

**Disambiguation.** There is none: `const`/`comptime const`/`var` declare,
and a bare `name = expr` reassigns. Assigning to an undeclared name is an
error that shows the `const`/`var` spellings; assigning to a `const` or
`comptime const` is an error naming the declaration and suggesting `var`.
Shadowing a visible name in an inner scope uses a fresh `const` or `var`
declaration. Same-scope redeclaration is always an error (D-VAL-4).
Parameters, `for` patterns, switch payload bindings, and local function
declarations bind by position and take no keyword; they are immutable.
Discarding a value is written `_ = expr`: it evaluates the expression and
binds nothing, so `const _ = expr`, `var _ = expr`, and
`comptime const _ = expr` are errors suggesting `_ = expr`. An error union
may be discarded this way, since the discard is explicit. A value that must
be finished exactly once, such as a join handle, may not: `_ = handle` is
still an error. `_` inside a destructuring pattern, as in
`const [a, _] = pair`, keeps working.

**Why.** Every declaration spells out whether the value may change, and a
bare assignment can only mean one thing. The earlier bare-binding form made
`name = expr` mean declaration or assignment depending on visibility, which
hid both intent and mistakes.

**Alternatives.** Bare immutable bindings (the original D-VAL-1): superseded
2026-12-29. A `val` keyword alongside `var`: rejected. `let`/`var`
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

Plain `const` is the runtime immutable binding; `comptime const` is the
compile-time constant; mutable bindings use `var`.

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
scope is an error. Shadowing a `const` with a `var` (or vice versa) in an
inner scope is allowed.

**Why.** Allowing inner shadowing makes `const x: T = x + 1` work and keeps closures
convenient. Forbidding same-scope shadowing catches copy-paste bugs like two
`const buf = ...` lines in one function body. A bare `name = expr` in an
inner scope reassigns the visible `var`; shadow it with a fresh `const` or
`var` declaration instead.

**Alternatives.** Forbid all shadowing (Go's linter culture). Rejected: it
forces invented names like `x2`, which hide intent.

### D-VAL-5 — Initialization

**Status: Accepted (2026-12-19).**

Every binding and storage location is initialized when it is created. There is
no uninitialized state and no `@undefined()` marker.

- A `var` binding without an initializer is zero-initialized to its type's
  all-zero value: `0`, `false`, zeroed aggregate fields, or `null` for an
  optional. `const` always requires an initializer (the value exists at run
  time). `comptime const` always requires a compile-time computable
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
friends) exists. Destructuring declarations use `const` or `var`;
destructuring also appears in `for` and function parameters. A bare pattern
only reassigns existing `var` names:

```
const [a, b] = pair
const Point { x, y } = p
[a, b] = pair   // reassigns existing var a and b
```

Destructuring an enum requires a `switch` (see
[04 Control flow](04-control-flow.md)); `const`/`var` only destructure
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

  ```va
  const f = fs.open(path)?
  defer f.close()
  ```
- **Q-VAL-2** (Closed 2026-12-20 by D-VAL-8) Are bindings allowed to be pattern-matched in `const`/`var`
  declarations, or is that `switch` only? (Products in `const`/`var`, sums in
  `switch`.)
- **Q-VAL-3** (Closed 2026-12-19 by D-VAL-5) There is no uninitialized storage.
  Every binding is zero-initialized or starts as an optional `null`; types with
  no valid all-zero value require an explicit initializer.
- **Q-VAL-4** (Closed 2026-12-20 by D-VAL-9) Does VA have `static`-style
  persistent storage inside functions? No — only compile-time `const`
  declarations are allowed inside functions; persistent mutable state is
  explicit at module scope.
- **Q-VAL-5** (Closed 2026-12-19; amended 2026-12-29) No `val` keyword:
  immutable runtime bindings use `const`, compile-time constants use
  `comptime const`, mutable bindings use `var`, and a bare `name = expr`
  only reassigns an existing `var`.

## Cross-references

- `defer` and `switch` are in [04 Control flow](04-control-flow.md).
- Destructors, if any, would live in [07 Memory](07-memory.md).
- Module-level visibility is in [08 Modules](08-modules-and-packages.md).
