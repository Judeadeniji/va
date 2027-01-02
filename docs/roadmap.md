# Roadmap

Each phase below builds an end-to-end testable slice of the OCaml compiler
(`src/`), moving from a minimal `exit(42)` walking skeleton to the full
v0.1 self-hosted standard library and testing/bench execution.

## Pipeline overview

| Phase | Compiler Layer | Core Ratified Invariants Enforced | Exit Gate |
|---|---|---|---|
| 0 | Driver & Walking Skeleton | D-CMP-3 (libc-free `.ll` → `opt -passes=verify` → `lld`), Q-STD-3 (`--freestanding`) | `va build` compiles a stub `main` to a native ELF/Mach-O/PE binary that exits 42. |
| 1 | Lexer, Parser & AST | `#[]` attributes vs. `@` intrinsics, D-FUN-5 rest params, D-TYP-21 (no v0 generics) | Round-trip AST snapshot tests pass across all v0.1 syntax forms and error recovery cases. |
| 2 | Name Resolution & Typed HIR | D-STD-10 Level-2 `builtin` branch pruning, D-SAF-12 `unsafe` gating, D-CON-2 `JoinHandle(T)` | Dead platform branches referencing missing syscalls compile cleanly; invalid `fmt` specs fail at HIR. |
| 3 | VA SSA MIR & Static Passes | D-CMP-2 UB-free MIR, D-CTL-9 flow analysis, D-MEM-9 must-consume handles, D-MEM-14 escape check | `va dump --mir` emits canonical SSA; unconsumed `JoinHandle`/`CancelSource` and frame escapes are rejected. |
| 4 | LLVM 23.1.x Lowering & Runtime | D-CMP-3 (no `poison`/`undef`/`nsw`/`nuw`/`fast-math`), D-ERR-13 / D-RUN-4 task panic unwind | Every generated `.ll` passes `opt -passes=verify`; traps and `defer` LIFO unwinds exit 101 with backtraces. |
| 5 | Freestanding Stdlib Core | D-STD-2 (collections), D-MEM-7/13, D-STD-10 (`io` vtables, pure-VA `fmt`, pure `time`) | Freestanding test suite passes with zero OS calls and zero `libc`/`libm` symbols. |
| 6 | Hosted OS, `thread` & `backdrop` | D-CON-1 1:1 OS threads, D-CON-8 `thread.scope`, D-CON-15 backdrop, D-CON-6 shared-state rule (data-race freedom not yet enforced) | Multi-threaded `thread.scope` + backdrop cancellation/deadline tests pass on Linux, macOS, and Windows. |
| 7 | `testing` & `bench` Runner | D-STD-10 (`check_oom`, `expect_panic`, seeded `Rng`, bench alloc counters) | `va test` and `va bench` run the entire v0.1 stdlib and compiler conformance suite. |

---

## Phase 0: Driver, Target Filtering & Vertical Walking Skeleton

Build the CLI shell and backend harness first so every subsequent compiler pass emits real machine code from day one.

- **CLI & Build Graph (`src/driver/`):** Implement `va build`, `va run`, `va test`, and `va dump --mir`, accepting `--target <arch>-<os>`, `--freestanding`, and `--mode debug|release_safe|release_fast`.
- **Package & File Discovery (D-STD-1, D-MOD-9, D-STD-10):** Resolve short-path stdlib packages from the toolchain root and filter source files by target suffix (`<stem>_<os>.va`, `<stem>_<arch>.va`, `<stem>_<os>_<arch>.va`, `<stem>_unix.va`, `<stem>_unix_<arch>.va`) before lexing.
- **LLVM 23.1.x & `lld` Harness (D-CMP-3):** Wire textual `.ll` emission → `opt -passes=verify` → `llc` / LLVM codegen → `lld`, plus a minimal C-free `_start` entry stub (exit syscall on Linux/macOS, `ExitProcess` on Windows).
- **Exit Gate:** Compile a hardcoded AST/MIR stub into a native executable with zero libc linkage and verify exit status 42.

## Phase 1: Lexer, Parser & Untyped AST

Implement a span-preserving frontend (`src/syntax/`) that records byte offsets for diagnostics and backtraces (D-RUN-4).

- **Lexer:** Tokenize integer/float literals, raw/escaped strings, `#[...]` attributes, `@` compiler intrinsics (D-CON-1), and operators (`|`, `?`, `try`, `defer`, `unsafe`).
- **Parser:** Build a recursive-descent declaration/statement parser with a Pratt expression parser covering:
  - **Type syntax:** `T | E` error unions (D-ERR-10/12), `?T` optionals, slices `[]T` / `[]const T`, raw pointers (D-TYP-8), structs, enums, tagged unions, and built-in `JoinHandle(T)` (D-CON-2).
  - **Declarations & control flow:** functions with variadic rest parameters (D-FUN-5), `defer`, `if`/`switch` (including compile-time `builtin` branches), `while`/`for`, `unsafe { ... }`, `extern`, `test "name" { ... }`, and `bench "name" { ... }`.
  - **Explicit syntax-level rejection** of user-defined generic type parameters (D-TYP-21) with a clear diagnostic.
- **Exit Gate:** Golden parser snapshot tests covering all grammar constructs, operator precedence, and malformed-input error recovery.

## Phase 2: Name Resolution, Type Checker & Typed HIR

Lower AST into a strongly typed High-level IR (`src/hir/`) while enforcing VA's compile-time pruning and safety boundaries.

- **Two-Pass HIR & Level-2 `builtin` Pruning (D-STD-10):**
  - Inject `builtin` compile-time constants (`os`, `arch`, `endian`, `ptr_bits`, `mode`, `os.is_unix()`).
  - Fold `if` and `switch` conditions that evaluate to `builtin` constants before name-resolving or typechecking branch bodies—pruning untaken branches so platform-specific syscalls in dead branches never trigger unresolved-symbol errors.
- **Type Checking & Built-in Parameterization:**
  - Check scalar widths (`i8`..`i128`, `u8`..`u128`, `f16`/`f32`/`f64`), automatic error-set merging on `T | E`, `try` unwrapping, slice mutability (`[]T` vs. `[]const T`), and `thread.JoinHandle(T)` (D-CON-2).
  - Resolve concrete vtable interfaces (`mem.Allocator`, `io.Reader`, `io.Writer`) and `fmt.Formattable` method signatures without user generics.
- **Compile-Time `fmt` & `unsafe` Validation:**
  - Validate `fmt` format strings in HIR for placeholder arity, positional/named bounds, and specifier-to-type compatibility (D-STD-10).
  - Gate raw pointer dereferences, `extern` calls, mutable module globals, and unchecked `bytes <-> str` intrinsics behind `unsafe` blocks (D-SAF-12, D-CON-6).
- **Exit Gate:** Typechecker negative-test suite verifying `unsafe` isolation, `fmt` format mismatches, `T | E` error propagation, and cross-OS dead-branch pruning.

## Phase 3: VA SSA MIR Lowering & Static Verification (D-CMP-2)

Lower Typed HIR into VA's custom SSA Mid-level IR (`src/mir/`), where all control-flow, lifetime, and trap invariants are verified before LLVM ever sees the program.

- **SSA MIR Construction & Printer:**
  - Lower expressions and structured control flow into explicit basic blocks with block parameters (or explicit phi nodes), typed SSA temporaries, and explicit load/store instructions.
  - Implement `va dump --mir` for deterministic textual MIR inspection and golden tests.
- **Static Verification Passes on MIR:**
  - **Flow Analysis (D-CTL-9):** Check definite variable initialization on all paths, flag unreachable code (D-CTL-7), and enforce compile-time must-consume linearity on `thread.JoinHandle(T)` (`.join()` or `.detach()` per D-CON-2) and `backdrop.CancelSource` (`defer src.close()` per D-CON-15).
  - **Frame Escape & Scope Analysis (D-MEM-14, D-CON-8, D-CON-15):** Track lexical/call-frame provenance across pointers, slices (`collections` `.view()` / `.as_str()`), and stack-linked Backdrop nodes (`with_deadline`, `with_timeout`, `child`). Reject any return, heap store, or unscoped `thread.spawn` capture that outlives its frame.
  - **Explicit Unwind & Trap Lowering (D-ERR-13, D-CTL-8, D-SAF-12):** Thread explicit LIFO `defer` cleanup edges onto both normal returns and panic-unwind paths; lower `unreachable` (D-CTL-8), integer overflow, slice bounds checks, and null-optional unwraps into explicit trap operations.
- **Exit Gate:** MIR verification tests proving that leaked `JoinHandle`/`CancelSource` values, escaping frame slices, and stack-linked Backdrops passed to `thread.spawn` fail compilation with exact source spans.

## Phase 4: LLVM 23.1.x `.ll` Codegen, ABI & Runtime (D-CMP-3, D-RUN-4)

Translate verified SSA MIR into textual LLVM 23.1.x IR (`src/codegen/llvm/`) with strict UB containment.

- **UB-Free Instruction Mapping (D-CMP-3):**
  - Emit checked arithmetic intrinsics (`@llvm.sadd.with.overflow.*`, etc.) branching to VA's panic trap handler—never emit `nsw`, `nuw`, `fast-math`, `poison`, `undef`, or LLVM `unreachable`.
  - Emit `@llvm.trap` / runtime panic calls for D-CTL-8 `unreachable` and failed bounds/null checks.
- **Data Layout & ABI:**
  - Lower slices (`ptr + len`), vtable fat pointers (`data_ptr + vtable_ptr` for `mem.Allocator`, `io.Reader`, `io.Writer`), compact error-tag unions (`T | E` per D-ERR-12), and word-sized vs. out-slot `JoinHandle(T)` returns (D-CON-2).
  - Emit `extern "C"` wrapper thunks with panic-to-abort barriers (exit 101) so panics never unwind across FFI boundaries (D-ERR-4).
- **Task-Bounded Panic Unwinding (D-ERR-13, D-RUN-4):**
  - Implement lightweight unwind tables / landing pads that execute LIFO `defer` blocks up to the enclosing thread/task boundary, capture a `T | PanicError` tag for `join()`, or print a `VA_BACKTRACE`-formatted stack trace and exit 101 at `main` or detached threads.
- **Exit Gate:** Every emitted `.ll` module passes `opt -passes=verify` cleanly; panic tests confirm LIFO `defer` execution, `join()` panic observation, and exit code 101 on unjoined panics.

## Phase 5: Freestanding Core Standard Library

Implement the OS-independent stdlib packages in pure C/`libc`-free VA (`stdlib/`), validating the compiler on real code before touching OS syscalls.

- **`mem` & `mem.heap` (D-MEM-2, D-MEM-7, D-MEM-10, D-MEM-13):** `Allocator` vtable, slice/alignment helpers, `mem.heap.fixed`, `mem.heap.arena`, and `mem.heap.debug` (poisoning, leak tracking, cross-thread mismatch checks).
- **`collections` & `string` (D-STD-2, D-STD-3):** `Bytes`, `String`, `IntList`, `IdList`, and `StrMap` supporting `in_frame()`, `on_buf()`, and `init(alloc)`, plus UTF-8 validation and `bytes <-> str` conversions.
- **`math` (D-CMP-3):** Integer overflow helpers and pure-VA / LLVM-intrinsic floating-point math (no `libm`).
- **`io` & `fmt` (D-STD-10):** Unified `io.Reader` / `io.Writer` interfaces, `SliceReader`, `FixedWriter`, `BufReader`/`BufWriter`, `SwitchReader`/`SwitchWriter`, `MultiWriter`, `TeeReader`, `io.sink()`/`empty()`/`zero()`, and the full `fmt` engine (including pure-VA Ryū/Dragonbox float formatting and `{:?}` structural debug).
- **`time` (pure subset) & `backdrop` (cancellation subset):** Proleptic Gregorian calendar math, UTC/fixed offsets, ISO-8601/RFC-3339 formatting/parsing, and `backdrop.root()` / `child()` views plus allocator-backed `backdrop.with_cancel(alloc)` returning `[OwnedBackdrop, CancelSource] | mem.AllocError` (node quarantined in the allocator until teardown; only the final owned close cancels).
- **Exit Gate:** Cross-compile and run a freestanding test binary exercising all Phase 5 packages with zero hosted OS imports.

## Phase 6: Hosted OS Layer, Concurrency & `backdrop`

Build the platform-specific `sys` backends (`_linux.va`, `_macos.va`, `_windows.va`, `_unix.va`) and hosted stdlib modules (D-STD-10, D-CON-1/2/6/8/15).

- **`sys` & `mem.heap.page`:** Raw syscalls on Linux (`mmap`, `munmap`, `futex`, `clock_gettime`, `openat`, `read`, `write`, `clone`), `libSystem` bindings on macOS, and `ntdll`/`kernel32` bindings on Windows (`VirtualAlloc`, `WaitOnAddress`, `CreateThread`).
- **`os`, `fs` & `time` (hosted):** `os.args()`, `os.env()`, `os.exit()`, `fs.File` implementing `io.Reader`/`io.Writer`, `io.stdin`/`stdout`/`stderr`, `time.Clock`, and IANA `tzdata` parsing (D-STD-8).
- **`sync`, `thread` & `backdrop` (D-CON-1/2/8/15):**
  - `sync.Mutex`, `sync.RwLock`, `sync.Condvar`, and atomics backed by OS futex/wait primitives and LLVM atomic instructions.
  - 1:1 OS `thread.spawn` / `thread.spawn_alloc`, `JoinHandle(T)`, lexically bounded `thread.scope`, concrete `Channel` types, and intrusive-waiter `backdrop.Backdrop` (`with_deadline`, `with_timeout`, `thread.scope` panic cancellation).
  - `debug` stack-trace symbolication/frame walking for D-RUN-4 panics.
- **Exit Gate:** Multi-threaded stress tests verifying `thread.scope` child panic cancellation (D-CON-15), `JoinHandle(T)` error/panic propagation (D-CON-2), and `fs`/`io` streaming across Linux, macOS, and Windows.

## Phase 7: Built-in `testing` & `bench` Runner (D-STD-10)

Wire the compiler's test and bench entrypoints (`src/driver/test_runner.ml` + `stdlib/testing/`) into a self-contained test harness.

- **Discovery & Execution:** Collect all `test "name"` and `bench "name"` symbols across target-filtered modules, apply `--filter` and `#[tag("...")]` predicates, and run each test in an isolated OS thread/task with its own `mem.heap.debug` `testing.allocator`.
- **Fault Injection & Assertions:** Implement `expect_*` diff formatters, `expect_panic` (via isolated child task `join()`), `testing.FailingAllocator` + `testing.check_oom` exhaustive OOM loops, deterministic seeded `testing.Rng` (`--seed`), `tmp_dir()`, and bench timing + allocation counters.
- **Exit Gate:** `va test` and `va bench` execute the full v0.1 compiler and standard library test suites with human, JSON, and TAP output modes.

---

## Status convention

This roadmap is not a decision record. It carries no `D-` ID and is not
ratified; it sequences work against decisions that **are** ratified. When a
phase's exit gate conflicts with a later decision, the decision wins and this
document is updated to match.

## Implementation status (2026-12-29, core slice 7; binding/CLI slice after)

Binding syntax changed by user ruling 2026-12-29: a bare `x = 2` only
reassigns an existing `var`; declarations use `const`, `comptime const`,
or `var` (docs/decisions/0069). Colored output and CLI user experience
(help with no arguments, per-command help, completions) were reworked in
the same slice. Implicit return was removed by user ruling the same day:
a function body's last expression is not returned, returning a value
takes an explicit `return`, and the return type is inferred from explicit
returns only (docs/decisions/0070).

Phases 0 to 4 are implemented and green (203 expect tests, 12 cram files).
Phase 5 (freestanding stdlib) and the stdlib parts of phases 6 and 7 remain
paused by user rule until the language core is stable and fully built; no
stdlib package bodies exist. Thread runtime exists for Linux x86_64 and
aarch64, and aarch64 is runtime-verified under qemu-aarch64 (hello,
thread spawn/join, panic). The six plumbing debts left by slice 6
(cross-module metadata, canonical type identity, comptime arguments,
ambiguity diagnostics, package cfg and lockfile, formatter coverage)
are closed; see docs/decisions/0068-core-slice-7-outcomes.md for the
itemized state and the remaining user acceptance items.
