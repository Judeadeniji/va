# 0099: Spawn failure cleanup finishes moved-in handles

Status: accepted 2026-12-31 (user ruling: safety ledger items 1 to
4, item 1 first). Implemented in codegen
(`llvm_emit_call_thread_cleanup`), the escape check, and the
thread-crossing classification.

## Decision

Spawn has no error channel, and adding one would change every spawn
signature, so a handle moved into a spawn is never handed back when
starting the child fails. Instead, each spawn site with a
must-consume argument or capture gets generated cleanup that runs
in the parent on clone failure, before `spawn` returns, finishing
arguments first and then captures, each exactly once. `join()` then
reports the failure as a panic-tagged result, so spawn stays
infallible-looking in the type system and the failure is documented
behavior, not a silent leak.

Finish semantics per handle kind:

- `fs.File`, `fs.FileReader`, `fs.FileWriter`: close the descriptor
  and discard the close error. There is nowhere for it to go, and
  the handle is consumed either way.
- `process.Child`: kill with SIGKILL and reap. Waiting alone could
  block the spawning thread for the child's whole lifetime, and
  SIGTERM can be ignored.
- `thread.JoinHandle`: detach, matching existing drop semantics. A
  detached child that already panicked follows the detached rules.
- `backdrop.CancelSource`: close, which cancels.
- `backdrop.OwnedBackdrop`: release one ownership reference; only
  the final release cancels.
- Sync handles: call the handle's own `deinit` when an instantiation
  exists in the program, preserving sender and receiver counts,
  waiter grants, and queued transferable value dropping. When no
  instantiation exists, runtime drop helpers are the fallback; a
  fallback receiver drop does not drop queued payload values, which
  stays container ownership work.

Cleanup is layout-driven and recurses through tuples, records,
structs, enum and union payloads selected by tag, optionals,
error unions, fixed arrays, and ranges. Capture layouts are traced
through closure literals, named functions, conversions, slot loads,
and block parameters. A function value whose captures cannot be
traced to one identical layout is rejected at the spawn site,
including inside `unsafe`.

## Admitted and rejected routes

Admitted, including inside `unsafe` and inside `thread.scope`:
`fs.File`, `fs.FileReader`, `fs.FileWriter`, and `process.Child` as
spawn arguments and spawn captures, alongside the must-consume
kinds that already crossed. Capturing a must-consume `var` is a
move, so the `var` capture rule no longer rejects it.

Still rejected with E0518 (E0517 for channel formations), including
inside `unsafe`:

- Child return values containing a resource handle: a detaching
  parent would strand the returned handle.
- Channel and synchronization payloads: queued discard and
  send-error forget are container ownership, not spawn cleanup.
- `parallel_chunks` elements and captures: workers share the value,
  so no single worker owns the obligation.
- A must-consume handle inside a slice or behind a pointer: that
  storage does not own the handle.
- Unknown-capture function values, as above.

## Testing

Debug builds honor `VA_SPAWN_FAIL_AFTER=<n>`: the first `n` spawns
proceed and every later clone fails. Release builds contain no hook
and never read the variable. `test/e2e/spawn_cleanup.t` proves
exactly-once finishing under forced failure by descriptor reuse,
child pid disappearance, closed-channel observation, receiver
deinit, backdrop cancellation, and join handle detach, plus the
retained rejections.

## Consequences, chosen

- A failing spawn can block in cleanup and has visible side effects
  (closed files, a killed child, a cancelled backdrop) even though
  no child ran. That is the price of never handing handles back.
- Close errors on the failure path are discarded. The obligation is
  finishing exactly once, not reporting.
- The overall no-UB promise for safe code is still not met; this
  closes the spawn failure leak only.
