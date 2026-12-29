# 0085: No pointers into optionals; `?*T` is the optional pointer

Status: Accepted (user direction 2026-12-29)

## Context

Taking the address of an optional payload, `&maybe.?`, produced a
pointer into storage whose tag could later be overwritten by
assigning `null`, leaving the pointer dangling from safe code
(UB ledger O15). The design docs already define the optional
pointer model (D-TYP-8, D-TYP-9, D-SAF-5): `*T` is strictly
non-nullable, `?*T` is `null` or a `*T` value with the same size
as `*T`, and unwrapping panics when absent. The compiler conflicted
with that model in one place: it accepted `null` where a plain
`*T` was expected.

## Decision

- There are no pointers into optionals. Address-of on a place
  reached by unwrapping an optional with `.?`, including fields,
  elements, and tuple members of the payload, is a compile error,
  in `unsafe` too. A pointer-receiver method call on an optional
  payload is rejected for the same reason, since it would take the
  payload address implicitly. Value-receiver methods and copying
  the payload out (`var value = maybe.?`, then `&value`) are
  unaffected.
- `?*T` is `null` or a `*T` value. Check for `null` or narrow
  first; unwrapping with the binding form or `.?` yields the `*T`,
  and `.?` panics on `null`.
- `null` is only the absent case of an optional type. Using it
  where a non-optional type is expected, including a plain `*T`,
  is a compile error naming the `?*T` form.

## Consequences

Safe code cannot hold a pointer that a later `null` assignment
invalidates through the optional itself. This closes UB ledger
O15. The no-UB promise is still not fully met; the remaining
ledger items stand.

Representation conformance landed 2026-12-29: `?*T`, `?[*]T`, and
`?[*:0]T` use the null niche, one pointer with address 0 as `null`,
so an extern C function returning `?[*:0]u8` receives a plain C
pointer. Nested `??*T` keeps a tag, because the inner optional can
itself be null.

Extension landed 2026-12-29: the same rule covers union and
error-union payloads. Narrowing (`@is_error`, `is`) makes the
payload readable, not addressable: address-of a payload place
(`&u.inner` for a narrowed `u : Big | E`, including through a
struct field holding the union) and pointer-receiver method calls
on a narrowed union value are compile errors, in `unsafe` too,
because assigning another variant would leave the pointer reading
stale payload storage from safe code. Address-of the whole union
(`&u : *(Big | E)`) and copying the payload out remain legal.
Verified trigger before the fix: `&u.inner`, then `u = E.Bad`,
then safe `p.x + p.y` read the overwritten payload.
