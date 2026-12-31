# 0102: @const_cast, safe for values and unsafe for slices

Status: accepted 2026-12-31 (user ruling: non-pointer const cast
does not need unsafe; pointer and slice const cast does).
Implemented in the compiler and mirrored in the language server
intrinsic list.

## Decision

`@const_cast(x)` joins the closed intrinsic set. It removes
constness from the type of `x` and emits no code. The only const
form in a VA type today is the read-only slice `[]const T`, so
stripping turns every `[]const T` in the type into `[]T`, including
ones nested in optionals, arrays, tuples, records, unions, error
unions, join handles, and pointer pointees. The result type is
derived from the argument; no expected-type annotation is required,
and an annotation that differs by more than constness is a plain
error, because the cast removes constness and never converts
between types.

## Safety rule

The gate follows whether mutation can reach the original storage:

- A value whose type contains no read-only slice (a number, an
  array, a struct copy, an already mutable slice) is returned
  unchanged in type. Copying it cannot mutate the original, so the
  cast is safe and needs no `unsafe` block.
- Stripping a `[]const T` hands out a writable view, a pointer plus
  a length, over storage that was promised read-only. That cast
  requires `unsafe`, where the programmer asserts the underlying
  storage really is writable. Writing through a cast of genuinely
  read-only storage, such as a string literal's bytes, is undefined
  behavior the programmer asked for, in the same class as a wrong
  `@align_cast` promise.

This keeps the read-only guarantee of `[]const T` intact in safe
code: safe VA still cannot write through a read-only view, and the
one way back is named, greppable, and gated. Provenance is
preserved through the cast, so a frame slice cast to writable still
cannot escape its function, and escape analysis sees the same
storage before and after.

## Boundaries

- A named type keeps its identity, so constness inside its fields
  cannot be stripped by casting the whole value. That is a plain
  error naming the fix: cast the read-only field itself. The same
  holds for a function type, whose signature is its identity.
- `str` is not a slice and is not converted. The error names
  `mem.bytes_from_str(s)` for the `[]const u8` view, which can then
  be cast inside `unsafe` when the bytes really are writable.
- A union whose members would become identical after stripping is
  rejected plainly; narrow first, then cast the narrowed value.
- In compile-time evaluation the cast is the identity on the value,
  as constness is type-level only. Whether it needed `unsafe` is
  decided by the checker before evaluation.

## Motivation

Generic code sometimes holds a read-only view of storage it owns
and knows is writable, for example a `[]const RetiredList(T)`
destination that `mem.copy` needs as `[]RetiredList(T)`. Before
this decision there was no spelling for that assertion at all, so
the program simply did not compile. `@const_cast` is that spelling,
with the safety obligation placed exactly where mutation becomes
possible.
