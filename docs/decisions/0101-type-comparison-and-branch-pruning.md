# 0101: Type comparison and compile-time branch pruning

Status: accepted 2026-12-31 (user ruling: all three forms).
Implemented in the compiler and mirrored in the language server
intrinsic list.

## Decision

Types compare at compile time in three forms:

```va
if T == i32 { return x + 1 }
if T != str { return 0 }
if @type_eq([]const u8, T) { return 1 }
if @type_eq(x, i32) { return x + 1 }
switch T {
    case i32 { return 1 }
    case Point { return 2 }
    else { return 0 }
}
```

The result is a compile-time `bool`. Identity is nominal and
canonical: aliases expand to their target, re-exports name the
original declaration, generic instantiations are the same type for
the same arguments and different types for different arguments, and
distinct structs with identical fields are different types.
Composite types compare by their parts, including slice constness,
optional and pointer wrappers, array length, vector lane and count,
tuples, records, function types, unions, and error unions.

`@type_eq(A, B)` joins the closed intrinsic set (D-MET-3). It is the
explicit form of `A == B` for the cases where full type syntax on
both sides reads better. `@type_eq(value, T)` is reflection:
whether the type of `value` is `T`. The value is typechecked but
not evaluated, asking about a call does not call it, and asking
about a must-consume handle does not consume it. A union value
reflects as the whole union until narrowed; a literal reflects as
its default type. The second argument is always a type. Types have no order: `<` on types is a plain
error naming `==` and `!=`. Comparing a type with a value is a plain
error naming the union test `x is i32` for the value question.

## Branch pruning

An `if` whose condition depends on a type, and a `comptime if` whose
condition is known at compile time, typecheck only the taken side.
The untaken side is parsed, so syntax errors cannot hide in it, but
its types are checked only in the instantiations and targets that
take it. A `switch` over a type likewise checks only the selected
arm body; case types themselves always resolve, duplicate cases are
an error, guards and payload bindings are rejected plainly, and an
`else` arm is required because the set of types is open-ended.

This resolves the D-MET-4 open sub-question for these conditionals:
parsed always, type-checked only if reachable. Target-fact pruning
keeps its existing rule: a branch may skip typechecking only when
the target facts alone prove it dead, and a mixed condition keeps
both sides checked where the non-target part is unknown.

A pruned conditional stays conditional through HIR and MIR, marked
as pruned. Code after an early return in the taken side is the
fallback for other instantiations, not unreachable code, and
reachability analysis treats both sides as possible. Return analysis
uses the taken side in the instantiation being checked; the untaken
side is checked in the instantiations that take it.

A type function may choose its returned type by comparing its
parameter, with `if` or with `switch`, and type comparisons are
compile-time constants usable in `comptime const`.

## Limits, stated plainly

- A plain `if` with an ordinary runtime condition checks both
  branches, exactly as before. Pruning needs a condition that
  depends on a type, or `comptime if` with a known condition.
- `comptime if` with a condition that is not known at compile time
  behaves as a plain `if`, as it did before this decision.
- A name bound to a type with `const` compares by the type it names
  when the binding is a type function result, as in
  `const IntList = List(i32)`. It still does not become usable as a
  type annotation; write the instantiation out there.
- A local value binding shadows a primitive type name in value
  position, because type and value namespaces are separate:
  `var i32 = 20` keeps working, and `i32` then names the variable.
