# 0096: Leading-dot shorthand resolves a member of the expected type

Status: accepted 2026-12-30 (user ruling). Implemented in the
compiler and mirrored in the language server.

## Decision

Where the expected type is known, `.name` and `.name(args)` resolve
`name` as a member of that type:

```va
var xs: collections.List(i32) = .on_buf(buf[0..4])
xs = .on_buf(buf[0..2])
var p: Point = .make(1, 2)
p = .make(3, 4)
var c: Color = .Green
```

Anything after the dot must be a member of the declared type: an
enum or error variant (payload variants included, so
`.Circle(radius: 1.0)` works), or a method callable on the type
itself, generic instantiations included, with type arguments taken
from the expected type. This supersedes the earlier enum-variant-only
rule.

Expected type positions include annotated bindings, assignment and
reassignment to a typed or inferred binding or place (field, array
or slice element, dereferenced pointer, tuple element), function
arguments, declared return types, record fields, array and tuple
elements, and branches where the expected type honestly propagates.
Reassignment carries the binding type whether it was annotated or
inferred at declaration.

## Limits, stated plainly

- No expected type, no shorthand: `var xs = .on_buf(buf)` is an
  error naming the fix. The editor offers nothing after a bare dot
  there and does not guess a type.
- An instance method cannot be shorthand, because shorthand has no
  receiver value. `.translated(1)` for a `Point` is an error naming
  that; write `value.translated(1)`.
- A field is not shorthand either; shorthand constructs a value of
  the expected type, it does not read a field.
- An unknown member is an error naming the expected type and the
  member, with a did-you-mean when a member is close.
- A member whose result is not assignable to the expected type
  errors like the explicit form.
- An optional or error-union expected type resolves through its
  payload: `var p: ?Point = .make(1, 2)` works. A general union with
  several non-error members does not pick one silently.
- Visibility is the explicit form's visibility. Shorthand reaches
  exactly what `Point.make(...)` or `List(i32).on_buf(...)` reaches,
  no more.

## Implementation note

The compiler desugars shorthand to the explicit qualified form
during generic expansion, where the written expected type is still
available, so generic instantiation, typechecking, and code
generation are identical to the explicit spelling. The formatter
preserves the shorthand spelling. The language server mirrors the
same expected-type resolution for completion, hover, definition,
signature help, and parameter hints, reassignment included.
