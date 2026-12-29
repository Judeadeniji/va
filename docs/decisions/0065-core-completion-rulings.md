# Core completion rulings (2026-12-28)

**Status:** Accepted (user-ratified 2026-12-28)
**Date:** 2026-12-28

Nine open questions from core stabilization were ruled by the user on
2026-12-28. These rulings govern the compiler core; stdlib packages resume
only when the core is stable and fully built.

1. **Intrinsic set.** One closed list in D-MET-3, extended with the D-SYS
   systems intrinsics (`@align_cast`, `@unaligned_load`, `@unaligned_store`,
   `@rotate_left`, `@rotate_right`, `@unchecked_index`). `@import` is part of
   the list. `@atomic_lock_free` and `@frame_alloc` are rejected for now and
   produce an unknown-intrinsic diagnostic.
2. **TypeInfo.** Minimal shape ratified: `{size, align}`. A richer comptime
   TypeInfo requires a future decision before stdlib depends on it.
3. **Const.** Plain `const` is a runtime immutable binding. `comptime const`
   is compile-time evaluated. Array lengths accept comptime const only.
4. **Closure capture.** A plain `fn` value may capture locals through a frame
   environment, escape-checked. `fn[alloc]` is required only when the
   closure escapes.
5. **Range.** Ranges have a distinct range type; they are not tuples and do
   not support tuple indexing.
6. **Return inference.** Uniform for all functions, private or public. No
   annotation requirement based on visibility; explicit annotation is
   allowed and checked. Mutual recursion resolves by fixpoint. Amended
   2026-12-29 (decisions/0070): there is no implicit return, so inference
   reads the explicit `return` expressions only, and a function with no
   `return` expressions is `void`.
7. **Errdefer on panic.** Errdefer does not run on panic; only defer runs
   during panic unwinding.
8. **Defer capture.** Variables read but not assigned in a defer body are
   snapshotted at registration (loop variables keep per-iteration values,
   later shadowing cannot hijack the defer). Assigned variables resolve at
   exit so writes persist.
9. **Visibility, namespaces, diagnostics.** Struct fields are private by
   default with granular per-field `pub` opt-in. Type and value namespaces
   are separate (a struct and a function may share a name). The diagnostic
   code registry is frozen: every emitted code must have a registry entry,
   enforced by `tools/check_diagnostic_registry.sh`.
