# 0084: `@name_of` for declarations, `@variant_of` for enum values

Status: Accepted (user direction 2026-12-29; supersedes decision 0080 D2)

## Context

Decision 0080 added `@name_of(x)` returning the variant name of an
enum value. Extending it to all declarations exposed a conflict: for
an enum local `c`, `@name_of(c)` could mean the binding name `"c"` or
the variant name `"Green"`, and for `builtin.os` it could mean the
declaration `"os"` or the variant `"linux"`. One intrinsic cannot
honestly do both, and declaration names are the rename-safe strings
logging, errors, and serialization keys need.

## Decision

### D1: `@name_of(decl): str` names a declaration, unevaluated

`@name_of` takes one declaration reference and returns its last
identifier as written, unqualified: types, type aliases, generic type
functions and instantiations (`@name_of(List(i32))` is `"List"`),
functions, module consts and vars, locals, parameters, fields with
or without an instance (`@name_of(Point.x)`, `@name_of(p.x)`), enum
variants, methods with or without an instance, module aliases, and
imported members (`@name_of(fmt.println)` is `"println"`). An alias
names itself as written, not its target. Primitive types name
themselves (`@name_of(i32)` is `"i32"`).

The operand is not evaluated: no side effects, no move, no
must-consume trigger, no narrowing invalidation, and no `unsafe`
block needed to name a mutable global or an allocator vtable field.
It is still resolved, so unknown names, private members, and missing
fields are plain diagnostics. The result is a compile-time constant
usable in `comptime const` position.

Calls are not declaration references and are rejected without being
checked as calls, with one exception: a generic type instantiation
such as `@name_of(List(i32))`, where `List` is a type function
returning `type`, is validated as an instantiation and names the
type function. Literals, closures, anonymous types, and a bare
`@import(...)` are plain errors suggesting the declaration form.

### D2: `@variant_of(value): str` names an enum value's variant

Enum variant naming moves to `@variant_of`, which joins the closed
intrinsic set. It takes one enum value (ordinary, payload, error, and
`builtin` fact enums) and returns the variant name:
`@variant_of(builtin.os)` is `"linux"` on a Linux target, while
`@name_of(builtin.os)` is `"os"` and `@name_of(c)` for an enum local
is `"c"`. It works in `comptime const` position. Formatting an enum
with `{}` still prints its backing integer (decision 0080 D3).

### D3: No qualified names

The result is always the last segment. Qualified or canonical names
are a different feature with stability problems; VA does not promise
module paths in strings.
