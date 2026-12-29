# Core slice 5 outcomes

Date: 2026-12-28

Implemented: optional entry point for build/run/check/test/bench/dump
(explicit file, else `entry` in va.toml, else src/main.va, with src/lib.va
for check/test/bench); comptime per-value monomorphization with array-length
substitution, indirect/imported comptime argument checks, exhaustive
reference walker with shadowing; thread.scope lexical ownership (block and
closure forms, return value, panic propagation, handle escape rejection),
backdrop deadline/timeout clock checks, defer close consumption timing;
detached panic message/location snapshot in the thread state block and
per-child alternate stack; Linux aarch64 clone thread runtime and stack
guard (build-verified, not run: no emulator in the build environment), with
a plain diagnostic on other targets; formatter block-comment preservation,
continuation indentation, spacing, idempotence on probe corpus; sanitizer
load/store access checks for address/undefined modes (near-allocation
registry, not full shadow memory; thread sanitizer still honestly rejected);
local package registry: `va publish [--dry-run] [--registry DIR]` and
version-only dependency resolution against `<registry>/<name>/<version>`
(default `$VA_REGISTRY` or `./registry`), recorded in va.lock. No hosted
registry exists; accepting the local registry as the v0 answer needs a user
ruling.

Adversarial audit fixes: out-parameter escape summary, closure capture
provenance, field narrowing invalidated by address-passing calls and
pointer-alias writes, optional equality lowering, closure capturing a
must-consume handle is itself must-consume (exactly one call).

Kept unchanged pending user ruling: `os.errno()` surface and scope detach
semantics (detach of a scope-registered handle is a no-op; the scope joins
it).

Still not fully built: formatter is a trivia-aware line formatter, not a
full AST pretty-printer; thread sanitizer race detection; hosted registry;
aarch64 runtime execution unverified; backdrop sibling cancellation on
child panic and node leak/close-versus-cancel distinction; comptime local
const references and struct size/align intrinsics. Stdlib remains paused
under the rule that it resumes only when the core is stable and fully built.
