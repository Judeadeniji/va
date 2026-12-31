# 0098: Two-level visibility, no pub(package)

Status: Accepted (user ruling 2026-12-31: "pub(package) is redundant...
packages only have one entry point... we should remove it").

## Decision

Visibility has two levels:

- Unmarked: a declaration or method stays in its defining module.
- `pub`: usable by other modules.

A package exports only what its entry re-exports, so a `pub` helper in
an internal module is shared inside the package without becoming
public API. That made a third level redundant for declarations and
methods.

Struct fields differ in one respect: an unmarked field is visible
inside the defining package, and a `pub` field is accessible wherever
the type can be named. Fields need the package level because the type
itself travels through the entry to other packages while its
internals must not: a sync handle's token field is used by the sync
package's modules and must stay unreachable from outside, or safe code
could copy or forge the handle.

`pub(package)` is a plain error naming the fix. Re-export still cannot
widen: publishing a declaration requires `pub` where it is defined.
