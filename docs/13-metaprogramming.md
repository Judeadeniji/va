# 13 — Metaprogramming

**Status:** Working draft. Nothing here is ratified.

## Scope

Compile-time evaluation, compiler intrinsics, conditional compilation, and the
generics question insofar as it is answered by compile-time evaluation. Macros
in the syntactic-expansion sense are explicitly out of scope.

## Compile-time evaluation

### D-MET-1 — `comptime`

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** A `comptime` block is evaluated during compilation:

```
const LIMIT = comptime {
    var n = 1
    while (n < 1000) n *= 2
    break n
}
```

`comptime` parameters allow a function to be evaluated with known arguments:

```
fn pow(comptime base: i32, exp: u32): i32 { ... }
```

The evaluator runs the same language, not a subset with different rules, and
has a step limit so that a runaway loop becomes a compile error instead of a
hang.

**Why.** Running the real language means there is no second semantics to
document and no "this works at runtime but not at compile time" surprises.

**Alternatives.** A separate const-expression language (C++ `constexpr` before
C++20, Rust `const fn` restrictions). Rejected: two languages is two sets of
bugs.

**Open sub-questions.** Can `comptime` code allocate? (Proposal: yes, through a
compile-time arena that is discarded afterwards.)

### D-MET-2 — No generics in v0

**Status: Accepted (2026-12-19).** See D-TYP-21 in
[02 Types](02-types.md). VA has no type parameters and no generic types in
v0. `comptime` exists for constants, conditional compilation, and
compile-time-checked formatting — it is not a generics mechanism in this
version.

The door is left open: if generics arrive later, the most likely model is
`comptime` type parameters (`fn max(comptime T: type, a: T, b: T): T`), which
reuses the evaluator described in D-MET-1 rather than adding a second
mechanism. That is a question for when the time comes (Q-TYP-1), not now.

**Why it matters here.** Without generics, `comptime` has a smaller job and a
smaller evaluator. It does not need to run the type checker over partially
known types, which is where most compile-time-evaluation bugs live.

## Intrinsics

### D-MET-3 — Intrinsic namespace

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Compiler intrinsics are prefixed with `@` and form
a closed, documented set: `@size_of(T)`, `@align_of(T)`,
`@offset_of(T, field)`, `@int_cast(x)`, `@truncate(x)`, `@bit_cast(x)`,
`@ptr_cast(x)`, `@byte_swap(x)`, `@clz(x)`, `@ctz(x)`, `@pop_count(x)`,
`@volatile_load(ptr)`, `@volatile_store(ptr, value)`, `@type_info(T)`,
`@type_eq(A, B)`, `@is_error(x)`, `@name_of(decl)`, and
`@variant_of(x)`. `@type_eq(A, B)` is the explicit form of the type
comparison `A == B` (decision 0101): a compile-time bool, nominal
identity, aliases expanded, re-exports naming the original
declaration. `@type_eq(value, T)` is the reflection form: whether
the type of `value` is `T`, with `value` typechecked but not
evaluated.
`@name_of(decl): str` returns the last identifier of a declaration
reference as written, unevaluated (types, functions, bindings, fields,
variants, methods, module members; a generic instantiation names the
type function). `@variant_of(x): str` returns the variant name of an
enum value (ordinary, payload, error, and `builtin` fact enums);
formatting an enum with `{}` prints its backing integer instead. See
decision 0084. They are not functions; they cannot be shadowed, passed, or stored. `@is_error(x)` is a
boolean check on an error union, and in an `if` branch it narrows `x` to its
error type (`error` or a declared `enum(error)` type) or to its success type
(D-ERR-3).

**Why.** A closed set is specifiable and testable. Intrinsics that can be
reassigned are a security and optimization hazard.

### D-MET-4 — Conditional compilation

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** No preprocessor. Conditions are compile-time `if` over builtin
constants:

```
comptime if (builtin.os == .linux) {
    // linux-only declarations
}
```

`builtin` exposes `os` (including `wasi`), `arch`, `abi`, `endian`,
`ptr_bits`, `simd_bits` (widest native vector register in bits, 0 where vectors scalarize), `optimize` (debug or a release flavour; there is no
`builtin.mode`, though the `--mode` flag keeps its name),
`compiler_version`, and `target_name`. The enums are closed, the facts
are per compilation, and they are not user-settable. A branch may skip
typechecking only when the target facts alone prove it dead; a
non-target part of a mixed condition is unknown, so
`TRACE && builtin.os == .linux` is skipped on Windows and checked on
Linux even if `TRACE` is false at runtime (decision 0079). Anything
else comes from the manifest as a compile-time constant.

**Why.** A textual preprocessor is a second language with its own scoping and
its own error messages. Compile-time `if` uses the real parser and the real
type checker, and unreachable branches are still parsed (so they cannot rot
silently into syntax errors).

Type comparison extends conditional compilation to generic code
(decision 0101). An `if` whose condition depends on a type
(`T == i32`, `@type_eq(T, i32)`, `@size_of(T) == 4`), a `comptime if`
whose condition is known at compile time, and a `switch` over a type
typecheck only the taken side or selected arm. Case types in a type
switch always resolve, duplicates are an error, and an `else` arm is
required. A plain `if` with an ordinary runtime condition checks
both branches.

**Open sub-questions.** Resolved for type-dependent and
compile-time-known conditionals by decision 0101: parsed always,
type-checked only if reachable, so platform-specific and
type-specific code can reference symbols that only exist on the side
that takes it.

## What is not included

- **No syntactic macros.** No `macro_rules`, no `#define`, no quasiquotation.
- **No procedural macros / compiler plugins.** The compiler has no plugin API.
- **No reflection at runtime.** `@type_info(T)` is compile-time only.
- **No code generation at runtime.** JIT is out of scope.

**Why.** Each of these is a language inside the language. The use cases they
serve — derive implementations, generate boilerplate — are better served by
compile-time evaluation once it exists, and by not needing the boilerplate in
the first place.

## Open questions

- **Q-MET-1** (Closed 2026-12-19) When generics arrive, they reuse
  `comptime` type parameters (D-MET-1 mechanism), not dedicated syntax.
- **Q-MET-2** (Closed 2026-12-20) Errors are reported with spans into the
  `comptime` block, and a note about which call triggered it.
- **Q-MET-3** Can `comptime` code read files (e.g. embed an asset at build
  time)? (Proposal: yes, through an explicit build-time API that records the
  file as a dependency, so incremental builds stay correct.)
- **Q-MET-4** Is there a way to iterate over struct fields at compile time
  (reflection) for serialization libraries?
- **Q-MET-5** Does `comptime` run before or after name resolution, and can it
  influence the module graph?
- **Q-MET-6** Does `comptime` show up in type reflection (e.g. `@type_info(T)` or
  any future reflection API), or is it erased from the runtime type system?
  (Proposal: keep this open until a reflection API is designed.)

## Cross-references

- Intrinsics used by memory and systems code: [07 Memory](07-memory.md),
  [11 Systems access](11-systems-access.md).
- Type system: [02 Types](02-types.md).
- Compiler pipeline: [12 Compilation](12-compilation.md).
