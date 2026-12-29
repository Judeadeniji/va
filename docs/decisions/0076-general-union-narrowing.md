# 0076: General union narrowing

**Status:** Accepted (user-ratified 2026-12-29)

## Decision

General unions such as `i32 | str` are implemented with narrowing,
not rejected. Literal unions, error unions, and optionals keep their
existing behavior.

- A general union value is a tag plus payload storage sized for the
  largest member. Assigning, returning, or passing a member value
  where the union is expected packs it with its tag. Duplicate
  members collapse to one.
- `switch` narrows by member type:

  ```va
  switch x {
      case i32 { return x }
      case str => |s| { return 7 }
  }
  ```

  Inside an arm, the scrutinee name has the member type, and the
  arrow form binds the payload under a new name. Primitive member
  types are written bare. A named or applied member type takes the
  arrow form, `case Point => |p|` or
  `case thread.JoinHandle(i32) => |h|`, so it cannot be confused
  with a record pattern. Slice, optional, pointer, array, record,
  and function member types are written as types, for example
  `case []i32 => |ys|`.
- `x is T` tests membership and narrows: in `if x is i32`, the then
  branch sees `x` as `i32` and the else branch sees the remaining
  members. Negation swaps the branches. `while x is i32` narrows in
  the loop body. The test also applies to error unions and
  optionals. It does not apply to a non-union value or to a type
  that is not a member; both are plain diagnostics with an example.
- Exhaustiveness is checked. A switch over a general union must
  cover every member or add an `else` arm, a guarded arm does not
  count as covering its member, and a duplicate type arm is an
  error. Error unions must cover the success type and the error
  type; optionals must cover the value type and `null`.
- Narrowing is invalidated by assignment, address taking, and calls,
  under the same rules as error narrowing. Assigning to a narrowed
  name ends the narrowing, so read the value into a new binding if
  it is needed afterwards. Narrowing does not carry past an
  early-return guard: `if !(x is i32) { return 7 }` does not narrow
  the code after it.
- Escape and must-consume checks see through unions. Returning a
  slice member that points into the current call is an escape error,
  and a thread handle inside a union must still be finished exactly
  once: narrowing to the handle and joining it discharges the
  obligation, and so does narrowing to a plain member, because the
  handle is then known to be absent.
