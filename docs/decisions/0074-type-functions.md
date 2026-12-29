# 0074: Type functions and compile-time values

**Status:** Accepted (user-ratified 2026-12-29)

## Decision

Type functions land before the standard library, so collections can be
built on them.

- A type parameter is written `T: type`. There is no `comptime`
  keyword on it, because a `type` is always known at compile time.
  Writing `comptime T: type` is a plain diagnostic that suggests
  `T: type`.
- A function with a type parameter is a template. Each distinct set of
  type arguments produces one concrete instantiation, checked on its
  own. There are no constraints to declare: operations in the body are
  checked per instantiation, and an error names the instantiation, for
  example `add(str)`, with a note pointing at the call site.
- A function that returns `type` is a type function. It takes only
  type parameters, because a type cannot depend on a runtime value.
  The usual form returns an anonymous struct:

  ```va
  fn List(T: type): type {
      return struct { items: []T, len: usize }
  }
  const IntList = List(i32)
  ```

  The same instantiation is the same type everywhere, and a different
  type argument is a different type: `List(i32)` and `List(str)` do
  not mix. Methods are ordinary functions whose first parameter is
  `self`, including generic ones such as
  `fn total(T: type, self: List(T)): usize`, called as `xs.total()`
  or `total(i32, xs)`.
- A function with type parameters, or with only compile-time
  arguments, may return a value: an aggregate, a string, an array, a
  struct. Bound with `const`, the value is computed at compile time
  and materialized for runtime use:

  ```va
  const cfg = make_config(i32)
  const s = greeting()
  ```

  Fields and elements are then read at runtime like any other
  constant. Restrictions, each with a plain diagnostic: a
  compile-time value cannot contain a pointer, because it would point
  into compile-time memory; runtime arguments cannot take part in
  compile-time evaluation; and materialized values have a size limit.
- Recursion and instantiation growth are capped. A template that
  instantiates itself with ever larger types, or a program that asks
  for too many distinct instantiations, gets a plain diagnostic
  instead of an unbounded compile.
- Escape and must-consume checks run on instantiations exactly as on
  hand-written code, so a generic container cannot smuggle out a
  frame slice or drop a thread handle.

Known limitation in this slice: templates are collected from the
current module only. Calling another module's generic function, or
using another module's type function, is not supported yet and must
land before standard library collections rely on it. Direct
construction of an applied type, `List(i32) { ... }`, does not parse;
bind an alias first (`const IntList = List(i32)`) or annotate the
binding (`const xs: List(i32) = { ... }`).

This supersedes the earlier no-user-generics rule for `v0`.
