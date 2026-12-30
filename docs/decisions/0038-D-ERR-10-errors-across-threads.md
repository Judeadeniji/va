# D-ERR-10 — Errors Cross Threads by Value

**Status:** Accepted (user-ratified 2026-12-21, amended)
**Date:** 2026-12-20
**Supersedes:** —
**Superseded by:** —

## Context

Error values need to cross thread boundaries via channels, mutex-protected state, and join results. VA needs to define how error tags and payloads behave across threads.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Errors cross by value with link-time resolved, process-unique opaque tags** (selected, amended) | Error tags are plain integers with process-wide unique IDs resolved at link time; error payloads are plain copied data under standard escape/race rules. | Error values move across channels and join results identically to any other value type; no thread-local state; no destructors; no runtime locks; incremental compilation stays fast. | Requires a link-time tag-resolution pass across compiled modules; pointer-bearing payloads crossing threads must satisfy escape/race restrictions. |
| **B — Per-thread error tag counters** | Each thread maintains its own error tag counter with thread-boundary remapping. | Simple implementation per thread. | Adds runtime synchronization overhead; breaks tag identity equality across threads without translation tables. |
| **C — Errors are not thread-safe** | Error values cannot cross thread boundaries; errors must be converted before threading. | Simplest to reason about. | Fragments error handling in concurrent code; forces ad-hoc manual wrapping. |

## Decision

**Accepted (user-ratified 2026-12-21, amended).** Error values (`T | E`) cross thread boundaries **by value** with no special marshaling, runtime registration, or destructors. Error tags are unique, process-wide integer IDs resolved at link time, and error payloads are plain copied data subject to VA's standard escape and thread-safety rules. A panicked task is observed at `join()` as a `T | E` value carrying a panic error tag (D-ERR-13); panics are not recoverable error values. Closes Q-ERR-3.

### Rules

- **Pass-by-value cross-thread semantics:** Because error tags are plain integers and error payloads carry no thread-local state or destructors, `T | E` moves across channels, mutex-protected shared state, and task `join()` results identically to any other value type.
- **Process-scoped tag uniqueness and opacity (D-ERR-12 reconciliation):**
  - Error tag IDs are guaranteed unique and consistent across all threads **within a single compiled binary/process**.
  - Tag values remain strictly **opaque** across separate builds, compiler versions, and FFI boundaries, and are outside the versioned VA internal calling convention (decision [0094](0094-versioned-internal-abi.md)). Tag integers are never exposed as stable public constants, and external/FFI boundaries still require explicit conversion per D-ERR-12.
- **Incremental-friendly link-time resolution (D-CMP-7 reconciliation):**
  - During separate/per-module compilation, the compiler emits canonical symbolic error identities rather than hardcoding global integers, preserving content-addressed incremental build caches across unrelated modules.
  - Final process-wide unique integer tag IDs are assigned at **link time** (via link-time tag table consolidation / linker symbol resolution).
- **Cross-thread payload safety (D-MEM-14, D-SAF-12, and D-CON-6 reconciliation):**
  - Error payloads sent across threads are copied by value and remain governed by VA's compile-time escape and concurrency rules.
  - **No frame-local references (D-MEM-14):** Error payloads cannot contain pointers or slices referencing lexical/call-frame memory, as the receiving thread executes outside the sender's frame lifetime.
  - **No safe data races (D-SAF-12 / D-CON-6):** Error payloads cannot transfer unsynchronized shared mutable references across threads in safe code.
- **Task panics (D-ERR-13):** Task panics do not unwind as catchable error values; `join()` surfaces a panicked task through a dedicated panic error tag in `T | E`.

## Why

- Consistent with VA's "errors as values" and "no hidden control flow" principles.
- Preserves errors-as-values uniformity across single-threaded and multi-threaded code.
- Guarantees `err == Error.Timeout` identity across threads without runtime locks.
- Keeps per-module incremental compilation fast.

## Consequences

- **Easier:** Error handling across threads is identical to single-threaded error handling; tag identity is consistent across threads.
- **Harder:** Requires a link-time tag-resolution pass across compiled modules and enforces escape/race restrictions on pointer-bearing error payloads crossing threads.

## Open questions

- None. Q-ERR-3 is closed by this decision.

## Open sub-questions (resolved)

- **Q-ERR-3 — Errors across threads:** Resolved — error values cross threads by value with link-time resolved, process-unique opaque tag IDs and value-copied payloads under standard escape and race rules.

**Note:** All open sub-questions are now resolved.
