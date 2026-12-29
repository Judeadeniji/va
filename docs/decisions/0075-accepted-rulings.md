# 0075: Accepted rulings closing the standard library gate

**Status:** Accepted (user-ratified 2026-12-29)

## Decision

Four pending questions were ruled on together. All four
recommendations were accepted as written:

1. The errno surface is named `os.errno()`. That name is final.
2. Detaching a child inside `thread.scope` does not unregister it.
   The scope still joins it when the scope exits.
3. The hosted package registry protocol and reference server exist.
   Deploying an official hosted registry happens later; it does not
   block the standard library.
4. Stale examples in the specification chapters are cleaned up
   alongside the standard library work, not before it.

With type functions (0074) and general union narrowing (0076) landed,
the gate on standard library work is cleared. Editor and LSP support
beyond the existing basics, and SIMD (0073), remain sequenced after
the standard library is stable.
