# 0092 Owner-qualified methods

Status: Accepted (Gate 4, 2026-12-30)

Note: the generic-owner spelling below is superseded by decision
0103 (owner binders, `List(T: type).init`).

Methods and associated constructors are defined owner-qualified:
`pub fn Arena.reset(self: *Arena)`, `pub fn List(T).init(T: type, ...)`.
The backing declaration is compiler-owned, keyed by resolved owner
identity plus method name, with an unspellable generated symbol. It is
not a module member: it cannot be called, imported, or re-exported by
name from any package. Visibility (`pub`, `pub(package)`, private)
governs receiver/associated calls only. `pub unsafe fn` methods may
only be called inside `unsafe`; `Backdrop.raw_node` is the stdlib
example, with its contract documented at the definition.

Name-shape method discovery (owner-prefixed `pub(package)` definitions,
first-underscore fallback, sync special cases) is removed. Legacy
prefixed definitions warn (W0003); `va fix` converts unambiguous ones
and leaves ambiguous helpers for manual conversion. `pub(package)`
means package visibility only; the 16 sync handle fields keep it until
the Gate 5 split decides co-location. Gate 5 remains blocked until
Gates 2-4 are accepted.
