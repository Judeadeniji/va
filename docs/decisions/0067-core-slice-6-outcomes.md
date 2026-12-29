# Core slice 6 outcomes (2026-12-29)

Status record, not a language decision. Stdlib remains paused by user rule
until the core is stable and fully built; no stdlib package bodies exist.

Done in slice 6:

- Full AST formatter with comment/doc preservation, 100-column wrapping,
  idempotent output, `fmt --check`.
- Thread sanitizer (`--sanitize thread`): vector-clock race detector over
  instrumented pointer loads/stores. Limits: last access per slot only,
  64 threads, extern/atomic accesses untracked, Linux x86_64/aarch64.
- aarch64 runtime verified under qemu-aarch64: hello, thread spawn/join,
  and panic (exit 101 with backtrace) all run.
- Backdrop: sibling cancellation on child panic inside `thread.scope`
  (including explicit join of a panicked child), deadline expiry reports
  a distinct error from cancellation, `close` distinct from `cancel`.
  Backdrop nodes are intentionally not freed (copied values may reference
  them); they use untracked allocation so sanitizers do not report leaks.
- Sum-type place assignment stale-tag bug fixed (store coercion), with
  regression probes across struct fields, index, deref, optional fields.
- Audit round 2 fixes: closure in struct field call, returning capturing
  closure rejected, must-consume laundering through closure parameters
  rejected, parameter slice stored to global rejected at call sites,
  global optional assignment, global slice literal backing, module const
  access loads the global instead of a function reference.
- Comptime: local comptime const, struct/enum/array size/align/offset,
  overflow is a compile-time error, cross-module comptime const, named
  argument order, string escapes, width-checked arithmetic, nested-block
  scope, local plain const visible, forward references.
- Packages: caret pre-1.0 semantics, target dependencies not dropped,
  `pub(package)` enforced, relative imports cannot escape the package
  root, lockfile uses SHA-256, git/tarball locked versions are real and
  require rev/sha256.
- Hosted registry protocol with reference server in
  `tools/registry_server.py` and publish/fetch round-trip verified
  locally. Deploying an official hosted registry is a user decision.
- Structured fuzz generator in `tools/fuzz_gen.py`, 60/60 matched.
- Sanitizer/runtime: detached threads are waited on before leak checks,
  spawn allocations are untracked runtime memory, allocation failure is
  checked, thread state enlarged for large spawn args/results, SIGSEGV
  message no longer claims only stack overflow.

Still open / needs user acceptance before stdlib:

- `os.errno()` as the errno public surface name (current behavior kept).
- `thread.scope` detach semantics: detach inside scope does not
  unregister; scope still joins at exit (current behavior kept).
- Official hosted registry deployment.
- Spec example debt: a few documentation examples are fragments or use
  ellipsis; one vision example expects implicit error discard.
