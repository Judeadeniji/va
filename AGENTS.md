# AGENTS.md — Engineering & Contribution Guide for VA

This document defines the rules, architectural invariants, coding standards, testing requirements, and workflow etiquette for AI coding agents working in this repository.

---

## 1. Project Identity & Authoritative Resources

VA is a C/`libc`-free systems programming language with explicit memory management, lexical frame regions, structured concurrency, and checked operations that panic instead of invoking undefined behavior (manual allocator ownership is a contract, not a proof; decision 0081), implemented in **OCaml** (`D-CMP-8`) and targeting **LLVM 23.1.x** (`D-CMP-3`).

**Naming note:** the language is **VA**, stylized **V∆** in display text (headings, prose branding, logo). Code, identifiers, CLI (`va build`, `va run`, `va dump --ir`), source extension (`.va`), and manifest (`va.toml`) stay ASCII `VA` / `va`. All docs spell the CLI `va`; keep new work on `va` and do not rewrite the roadmap unless asked.

### Primary Sources of Truth
Before designing or modifying any compiler pass, standard library module, or language behavior, consult the ratified specification:

| Path | Contents |
| :--- | :--- |
| `docs/README.md` | Master specification index, "Settled so far" table, decision status conventions (`Proposed` / `Accepted` / `Rejected` / `Superseded`), and the working process. |
| `docs/00-vision.md` – `docs/18-specification-and-ecosystem.md` | Thematic specification chapters (syntax, types, control flow, functions, errors, memory, modules, stdlib, concurrency, compilation, runtime, safety). |
| `docs/decisions/0001-*.md` – `0064-*.md` | Individual Architectural Decision Records (ADRs). Currently 62 `Accepted`, 3 `Superseded`, plus `0000-template.md`. |
| `docs/roadmap.md` | Seven-phase build pipeline and the exit gate for each phase. Read it before starting a new compiler layer. |
| `src/` | OCaml compiler pipeline scaffold: `va.base` (`src/base/`: span, source_file, diagnostic, target), `va.syntax` (`src/syntax/`: token, `lexer/`, `ast/`, `parser/`, ast_pp), `va.hir` (`src/hir/`: hir, builtin_prune, name_res, `typeck/`, hir_pp), `va.mir` (`src/mir/`: mir, lower_hir, flow_check, escape_check, mir_pp), `va.codegen` (`src/codegen/`: `llvm_emit/`, verify_ub_free), `va.driver` (`src/driver/`: discovery, driver), and the thin `src/main.ml`. Modules are skeleton placeholders; big components live in folders. |
| `stdlib/` | Pure C/`libc`-free VA packages at `stdlib/<pkg>/index.va`, loaded by the driver as ordinary modules with package-name identity. Real sources: `mem`, `heap` (fixed, growing arena, page, GPA, debug), `io`, `fmt` helpers, `collections`, `math`, `time`, `string`, `fs`, `os`, `process`, `thread`, `backdrop`, `testing` (failing allocator only), `sync` (atomics, `fence`, Mutex, RwLock, Frozen, channels, BytesChannel, Once, Semaphore, WaitGroup, Condvar; decision 0088). Compiler-backed for now: `builtin` (compiler-generated per compilation, no `stdlib/builtin/` folder; inspect with `va dump --builtin`), `debug`, plus the `fmt` print family, `thread.spawn`/`thread.scope` forms, and hosted runtime helpers under `__va_host_*`. See `docs/decisions/0078-stdlib-phase6-hosted.md`. |
| `test/` | Three layers: `test/harness/` (`test_harness` library: in-memory `Test_harness` helpers), inline `ppx_expect` tests (`test/test_pipeline_smoke.ml`), `test/unit/` (alcotest + qcheck; empty so far), and `test/e2e/` (cram enabled; no `.t` files yet). |
| `GOVERNANCE.md` | How decisions are proposed, ratified, and recorded. |

---

## 2. Non-Negotiable Architectural Invariants

Every change in `src/` and `stdlib/` must uphold these ratified `v0.1` invariants:

1. **Zero C / `libc` / `libm` Dependency (`D-CMP-3`, `D-STD-10`):**
   - Neither the VA runtime nor `stdlib/` links against `libc` or `libm`.
   - Hosted OS operations call OS kernel interfaces directly (Linux raw syscalls, macOS `libSystem`, Windows `ntdll`/`kernel32`) inside platform-gated `sys` modules.
   - Floating-point math and formatting (including Ryū/Dragonbox-class float formatting in `fmt`) are implemented in pure VA or LLVM intrinsics.
2. **Strict LLVM UB Containment (`D-CMP-2`, `D-CMP-3`, `D-CTL-8`):**
   - **NEVER** emit LLVM `unreachable`, `poison`, `undef`, `nsw`, `nuw`, or `fast-math` flags from MIR-to-LLVM lowering.
   - Lower `unreachable` (`D-CTL-8`), integer overflow in safe/checked modes, slice bounds checks, and null-optional unwraps to explicit runtime panic traps (`@llvm.trap` or VA panic runtime calls).
   - Every emitted `.ll` file must pass `opt -passes=verify`.
3. **Zero Undefined Behavior in Safe VA Code (`D-SAF-12`, `D-CON-6`): the promise, not yet fully met.**
   - The goal is that safe VA code cannot exhibit memory corruption, dangling frame slices, uninitialized reads, or data races. That is not true today, and no doc, book chapter, or diagnostic may claim it is until it is.
   - What holds today (decision 0081): compiler-checked operations (bounds, slicing, checked arithmetic, division, copy lengths, frame escape) panic instead of invoking undefined behavior. Manual allocator ownership is a contract, not a proof: double free, use after free, mismatched allocator/length/alignment, using a slice after a successful resize or remap, and forged views can corrupt memory or crash from safe-looking code. The debug allocator detects some of these; it prevents nothing.
   - Closing the gap is required work, not optional polish: keep fixing until the promise holds, and update this invariant only when the fix is verified, not when it is planned.
   - Unsafe operations (raw pointer dereference `D-TYP-8`, `extern` FFI calls, mutable module globals, unchecked `bytes <-> str` conversions, unsynchronized cross-thread shared mutable state) must be gated behind `unsafe` blocks.
4. **Zero Hidden Allocations & Zero Hidden Runtime (`D-MEM-7`, `D-MEM-14`, `D-CON-1`, `D-CON-12`):**
   - Never introduce a global default allocator, hidden background thread pool, or implicit heap allocation.
   - Dynamic allocation takes an explicit `mem.Allocator` (`D-MEM-2`), a lexical/call-frame region (`D-MEM-14`), or a caller-provided slice (`on_buf`).
   - `v0.1` concurrency is **1:1 OS threads only** (`D-CON-1`). Color-free M:N tasks, the netpoller, `net`, and `#[blocking]` FFI handoff are deferred post-`v0.1` inside an explicit `Allocator`-backed `Executor`.
5. **Type Functions (`docs/decisions/0074-type-functions.md`):**
   - User generics are type functions: `fn List(T: type): type`, with no `comptime` keyword on the type parameter. Each instantiation is monomorphized and checked on its own; errors name the instantiation.
   - Templates cross modules: `m.max(i32, ...)`, `m.List(i32)`, re-exported generics, and generic methods instantiate in the importer under the defining module's canonical identity, so diamond imports share one instantiation. Private templates stay private; a public template body may use its own module's private helpers.
   - Built-in compiler-parameterized constructs (`T | E`, `?T`, `[]T`, `thread.JoinHandle(T)`) and concrete vtable fat pointers (`mem.Allocator`, `io.Reader`, `io.Writer`) remain.
6. **Syntax & Namespace Discipline (`D-STD-1`, `D-CON-1`, `D-CON-15`):**
   - Attributes use `#[attr]` (e.g., `#[tag("slow")]`, `#[allow(...)]`). `@` is strictly reserved for compiler intrinsics (`@intrinsic`).
   - Standard library packages use short top-level paths (`import "collections"`, `import "backdrop"`, `import "builtin"`)—never a `std.` root prefix.
   - `backdrop.Backdrop` replaces `CancelToken` everywhere and is passed as the **first parameter** of blocking stdlib functions (`D-CON-15`).
7. **Manifest Linking Section Is `[link]` (decision 0095, ruled 2026-12-30):** The `va.toml` section for everything linked into the final binary is `[link]`, with `assembly`, `libs`, and later `objects` keys, and dependency packages' entries are honored. Do not write `[native]` in new code, docs, manifests, or design work. `[native]` is the old name, pending rename: the compiler still accepts only `[native]` today, so do not claim `[link]` works until the implementation slice lands, and when it lands `[native]` becomes a plain error naming the fix, with no alias.

---

## 3. OCaml Compiler Coding Guidelines (`src/`)

### 3.1 Modular Library DAG & Stateless Passes
`src/` is organized as a strict directed acyclic graph of Dune libraries so every pass can be invoked in-memory on raw strings or upstream IR values without spawning a binary:

```text
va_base -> va_syntax -> va_hir -> va_mir -> va_codegen -> va_driver -> src/main.ml
```

Dune `(name ...)` fields are snake_case (`va_base`, `va_syntax`); the dotted namespace lives in `(public_name va.base)`, `(public_name va.syntax)`, etc., and dependencies may use the public name (`(libraries va.syntax)`). Module paths stay `Va_base`, `Va_syntax`, `Va_hir`, `Va_mir`, `Va_codegen`, `Va_driver`.

- **No global mutable state:** Never use top-level `Hashtbl`s, `ref` counters, or global diagnostic buffers in library modules. Thread `Target.t`, symbol tables, and `Diagnostic.Sink.t` explicitly.
- **No process side effects in passes:** `base`, `syntax`, `hir`, `mir`, and `codegen` must perform zero file I/O and never call `exit` or `failwith` on user program errors. Only `driver` and `main.ml` touch the filesystem or external tools (`opt`, `lld`).
- **Granular entrypoints:** Expose expression-, item-, and module-level entrypoints (`parse_expr`, `parse_file`, `lower_expr`, `lower_module`, `lower_fn`, `emit_module`) so tests can target single constructs directly.

### 3.2 OCaml Style & Type Discipline
- **Explicit `.mli` interfaces:** Every public module in a `va_*` library must ship a clean `.mli` hiding internal helper state. New modules start with their `.mli`; never widen a public surface without updating it.
- **Exhaustive pattern matching on IR types:** Never write wildcard catch-all branches (`| _ -> ...`) when matching on core `Ast`, `Hir`, or `Mir` sum types. Exhaustive matches guarantee the OCaml compiler flags every pass that needs updating when a new IR node is added.
- **Span preservation:** Every AST, HIR, and MIR node and every `Diagnostic.t` must carry an accurate `Span.t` — `{ file_id; start_off; end_off }`, a half-open UTF-8 byte range, with `Span.dummy` reserved for compiler-synthesised nodes (`D-DIA-5`) — for diagnostics and `VA_BACKTRACE` reporting (`D-RUN-4`).
- **Result types over exceptions:** Use `('a, Diagnostic.t list) result` across pass boundaries. Reserve OCaml exceptions strictly for internal compiler bugs (ICEs).
- **Deterministic printers:** Maintain canonical, stable textual printers (`Ast_pp`, and `Hir_pp` / `Mir_pp` as those layers land, for `va dump --ir`) with deterministic iteration order (never iterate directly over unsorted `Hashtbl` keys when emitting IR or diagnostics).
- **Comment discipline:** Do not write narrating comments that restate what code does. Write concise comments **only** to document non-obvious compiler invariants, ABI layouts, or safety proofs (referencing decision IDs like `(* D-CTL-9: JoinHandle must be consumed on all paths *)`).

### 3.3 Modularity: Folders for Big Components & 600-Line File Cap
- **Big components are directories, not files.** Anything with more than one responsibility — lexer, parser, AST, name resolution, typechecker, MIR lowering, flow analysis, escape analysis, LLVM emission, driver — lives in its own folder with a small public facade and focused implementation files beside it:
  - `src/syntax/lexer/` — facade `lexer.ml/.mli` plus private helpers prefixed `lexer_` (e.g. `lexer_scan.ml`)
  - `src/syntax/parser/` — facade `parser.ml/.mli` plus `parser_expr.ml`, `parser_stmt.ml`, ...
  - `src/hir/typeck/` — facade `typeck.ml/.mli` plus per-concern files
  - `src/codegen/llvm_emit/` — facade `llvm_emit.ml/.mli` plus per-concern files
  - Leaf modules (`Span`, `Source_file`, `Diagnostic`, `Target`, small printers) stay single files.
- **Public names stay stable when splitting.** A folder's facade defines the module name callers use (`Va_syntax.Lexer.scan`, `Va_syntax.Parser.parse_expr`); private helper modules are hidden behind the facade's `.mli`. Libraries with subfolders put `(include_subdirs unqualified)` at the top level of their `dune` file and prefix helper modules with their component name to avoid collisions.
- **600-line cap:** No `.ml` or `.mli` file — compiler, harness, or test — may exceed **600 lines**. When a file passes roughly 500 lines and is gaining responsibilities, split it into its folder. Do not shrink code by compressing formatting or moving logic out of OCaml to dodge the cap. Facades stay thin (re-exports and types only).
- A single file that truly needs more than 600 lines is a signal to split by responsibility, not a reason for a waiver.
- **Automated enforcement:** `sh tools/check_organization.sh` is the executable source of truth for the mechanical rules below and runs automatically as part of `dune runtest` (via the root `dune` file). It fails on:
  - any `.ml`/`.mli` under `src/`, `test/`, or `tools/` exceeding 600 lines;
  - any library `.ml` under `src/` (except `src/main.ml`) or `test/harness/` missing its sibling `.mli`;
  - a `src/<layer>` directory that is not one of `base`, `syntax`, `hir`, `mir`, `codegen`, `driver`, lacks `(name va_<layer>)`, `(public_name va.<layer>)`, or the `va_<layer>.ml/.mli` facade, or has source subdirectories without `(include_subdirs unqualified)`;
  - helper modules in `src/<layer>/<component>/` not named `<component>.ml`, `<component>.mli`, or `<component>_*`;
  - Dune library dependencies outside the allowed DAG and whitelist: `base` → none, `syntax` → `va.base`, `hir` → `va.syntax`, `mir` → `va.hir`, `codegen` → `va.mir`, `driver` → `va.codegen cmdliner unix`; `src/main.ml`'s `src/dune` → only `va.driver`;
  - code in the pure layers (`base`, `syntax`, `hir`, `mir`, `codegen`) containing OS/process/filesystem/output calls (`Unix.`, `Sys.`, `open_in`, `print_endline`, `Printf.printf`, bare `exit`, etc.) or top-level mutable state (`let ... = ref`, `Hashtbl.create`).
- Changing an allowed layer, facade, helper naming rule, or dependency whitelist requires updating both `tools/check_organization.sh` and this section in the same change. Never bypass or weaken the checker to land a file; split or move the code into its proper layer/component instead.
- **Formatting:** all `.ml`/`.mli` under `src/`, `test/`, and `tools/` must be clean under `ocamlformat` at the version pinned in `.ocamlformat`; `check_organization.sh` section 5 enforces this inside `dune runtest` (and `"ocamlformat" {with-test}` is a dependency in `va.opam`). Format with `ocamlformat --inplace <file>`. When placing a docstring between two declarations in a `.mli`, surround it with blank lines — an unseparated docstring triggers Warning 50, which makes ocamlformat refuse to process the file.

### 3.4 Compiler Pass Responsibilities
- **Parser (`va_syntax`):** Parse all syntax in both branches of `if`/`switch` (including untaken `builtin` branches) so dead platform code cannot harbor syntax errors (`D-STD-10`).
- **HIR (`va_hir`):**
  - Perform **Level-2 `builtin` constant folding and dead-branch pruning** *before* name resolution and typechecking of branch bodies (`D-STD-10`).
  - Validate `fmt` format strings (placeholder arity, index bounds, specifier types) at compile time (`D-STD-10`).
  - Enforce `unsafe` block boundaries (`D-SAF-12`).
- **MIR (`va_mir`):**
  - Represent control flow in strict SSA with explicit basic blocks, block parameters/phis, typed values, and explicit `load`/`store` operations (`D-CMP-2`).
  - Run `D-CTL-9` flow analysis (definite initialization, unreachable code `D-CTL-7`, must-consume linearity for `JoinHandle(T)` per `D-CON-2`/`D-MEM-9` and `CancelSource` per `D-CON-15`).
  - Run `D-MEM-14` escape analysis (reject escaping frame slices/pointers and stack-linked `Backdrop` nodes passed to unscoped `thread.spawn`).
  - Thread explicit LIFO `defer` cleanup edges onto normal returns and task-bounded panic unwind paths (`D-ERR-13`).
- **Codegen (`va_codegen`):**
  - Emit deterministic LLVM 23.1.x textual `.ll` (`D-CMP-3`).
  - Emit panic-to-abort barriers (`exit 101`) around exported `extern "C"` functions (`D-ERR-4`).
  - Run `Verify_ub_free` on emitted `.ll` text in tests.

---

## 4. VA Standard Library Guidelines (`stdlib/`, once it exists)

- **Platform isolation:** Split OS-specific implementations using `<stem>_<os>.va`, `<stem>_<arch>.va`, `<stem>_<os>_<arch>.va`, `<stem>_unix.va`, or `<stem>_unix_<arch>.va`, plus `import "builtin"` compile-time branches (`D-STD-10`).
- **Freestanding compatibility (`Q-STD-3`):** Keep pure data structures (`collections`, `string`, `math`, `io` interfaces/adapters/sinks, `fmt` writer/buffer/frame/allocator targets, `time` calendar/UTC/buffer-TZ, `backdrop` cancellation) free of hosted OS imports so `--freestanding` builds compile cleanly.
- **Explicit error unions (`D-MEM-10`):** Fallible allocation and I/O operations return `T | AllocError` or `T | IoError`—never nullable `?T` for error conditions.
- **Unified `io` & `backdrop`:** Accept `io.Reader` / `io.Writer` for byte streams and `bd: backdrop.Backdrop` as the first parameter for blocking operations (`D-STD-10`, `D-CON-15`).

---

## 5. Testing Strategy & Verification Gates

Never rely solely on slow end-to-end binary execution to test compiler features. Test every feature at the lowest pass boundary where its logic lives:

1. **Isolated Pass Snapshot Tests (`ppx_expect` inline tests, e.g. `test/test_pipeline_smoke.ml`):**
   - Use the shared `test/harness` library's `Test_harness` module (`parse_expr_exn`, `parse_file_exn`, `hir_of_string ~target`, `mir_of_string ~target`, `mir_errors ~target`, `llvm_ir_of_string ~target`) to test parsing, Level-2 `builtin` pruning, type errors, `D-CTL-9` must-consume diagnostics, `D-MEM-14` escape errors, and `.ll` instruction emission in-memory without spawning `lld` or a compiled binary. Keep every test file under the 600-line cap (§3.3); split by area when needed.
2. **Unit & Property Tests (`alcotest` + `qcheck`, under `test/unit/`):**
   - Test lexer edge cases, operator precedence, error-set merging, and randomized AST/MIR generation asserting `Verify_ub_free` holds across all valid programs.
3. **End-to-End Binary Tests (Dune `cram` `.t` files under `test/e2e/`):**
   - Reserve `cram` tests for full pipeline verification (`opt -passes=verify` -> `lld` -> executing native binaries and verifying exit codes `0`, `42`, and `101` for unjoined panics).

### Mandatory Verification Commands Before Finishing Any Task
- **Compiler / Test changes:** Run `dune build` and `dune runtest` (and `opt -passes=verify` on any generated `.ll` artifacts).
- **Documentation changes (`docs/`):** There is no link-check or table-pipe script in the repository yet; check relative links and table column counts by hand, and verify you have not silently flipped a decision's `Status:` line.

---

## 6. Do's and Don'ts

| DO | DON'T |
| :--- | :--- |
| **DO** read the relevant `docs/decisions/` ADR before implementing a feature. | **DON'T** invent unratified syntax, attributes, or stdlib APIs not in `docs/`. |
| **DO** test individual compiler passes in-memory via `Test_harness` and `ppx_expect`. | **DON'T** spawn subprocesses or compile full binaries just to test parsing, typechecking, or branch pruning. |
| **DO** keep `Ast`, `Hir`, and `Mir` pattern matches exhaustive. | **DON'T** use wildcard `_ ->` matches on core IR variants or global mutable state in `src/`. |
| **DO** emit explicit trap checks for overflow, bounds, and `unreachable`. | **DON'T** emit LLVM `unreachable`, `poison`, `undef`, `nsw`, `nuw`, or `fast-math`. |
| **DO** keep `stdlib/` 100% C/`libc`/`libm`-free. | **DON'T** link `libc` or introduce hidden global allocators or background threads. |
| **DO** put big components (lexer, parser, typechecker, codegen, driver) in folders behind a thin facade, and split files before they pass 600 lines. | **DON'T** let any `.ml`/`.mli` file exceed 600 lines or grow a multi-responsibility monolith. |
| **DO** flag spec ambiguities or conflicts directly to the user before coding around them. | **DON'T** silently alter ratified `Accepted` decisions, change a `Status:` line, or run `git commit` / `git push` unless explicitly asked. |

---

## 7. Agent Workflow & Git Etiquette

1. **Check Context First:** Inspect `git status` and read the relevant `docs/` sections and target `.mli` interfaces before editing files.
2. **Minimal, Focused Diffs:** Keep edits scoped to the requested task. Do not reformat unrelated files or refactor passing modules opportunistically.
3. **Verify Before Reporting:** Run `dune build` / `dune runtest` (for code) or the manual docs checks above, and include exact pass/fail results in your final response.
4. **Never Auto-Commit:** Leave changes uncommitted in the working tree (unless explicitly instructed to commit) and summarize modified files clearly.

---

## 8. The VA Book Stays Current

`docs/book/` is the user and agent guide to VA as it works today. It is part of the codebase, not an afterthought (user rule, 2026-12-29: update the book when we modify the codebase).

- Any change to language syntax or semantics, the typechecker, codegen behavior, diagnostics, the CLI, tooling, or the standard library must update the affected book chapters in the same slice, before that slice is reported done. A slice that changes user-visible behavior and leaves the book describing the old behavior is not finished.
- New features get taught, not just mentioned: motivation, rules, a worked example, common mistakes, and the relevant appendix entries (syntax, intrinsics, CLI, agent guide) updated to match.
- Removed or changed behavior gets removed or changed everywhere it appears, including status notes. When a limitation the book status-notes is fixed, delete the note and teach the working form. When a change introduces a limitation or known bug, status-note it honestly at the point of use.
- Every complete program in the book (```` ```va ```` blocks) must compile and run against the current compiler with the output shown. Fragments use ```` ```va-fragment ```` and are introduced as fragments in prose. Re-verify the examples in every chapter you touch, and re-verify the whole book after changes that could invalidate examples elsewhere (syntax, stdlib signatures, CLI output, diagnostic wording). The whole-book check is `python3 tools/check_book_examples.py "$(pwd)/_build/default/src/main.exe"` (absolute path, it runs examples from temp dirs) and it must pass; run it in any slice that touches the book, the language, stdlib signatures, or diagnostics. Nothing is imported implicitly, so every name a program or self-contained fragment uses (`io.IoError` included) needs its `@import` in the same block; a fragment that shows imports or a `main` must be copyable apart from companion files the prose names.
- Book voice: plain teaching prose, no internal decision IDs, no em dashes. Document the compiler as it behaves; where spec and compiler disagree, document the compiler, status-note the gap, and flag the disagreement to the user.
- Purely internal refactors with no user-visible effect need no book change, but say so in the slice report rather than skipping silently.
