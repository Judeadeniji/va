# Nyx design documents

Working documents for the design of Nyx. Nothing in this directory is a
finished specification. Every document records **proposals**, the reasoning
behind them, and the questions that are still open.

The compiler will not be written from these documents until the decisions in
them are ratified. Treat them as a design notebook with stable addresses.

## How to read these

- Documents are numbered so cross-references stay stable.
- Decisions carry an ID of the form `D-<AREA>-<n>` and a status:

  | Status | Meaning |
  | --- | --- |
  | **Proposed** | Written down, not agreed. Expect it to change. |
  | **Accepted** | Agreed. May still be revised by a later decision. |
  | **Rejected** | Considered and dropped. The reasoning stays for the record. |
  | **Superseded** | Replaced by another decision. The replacement is linked. |

- Open questions carry an ID of the form `Q-<AREA>-<n>`. A question is closed
  when a decision answers it, or when we explicitly decide to drop it.
- Standalone decision records go in `docs/decisions/` when a decision needs
  more argument than a section can hold. Template: `docs/decisions/0000-template.md`.

## The documents

| # | Document | Covers |
| --- | --- | --- |
| 00 | [Vision and overview](00-vision.md) | Purpose, audience, pillars, non-goals, what v0.1 is |
| 01 | [Syntax and grammar](01-syntax-and-grammar.md) | Lexing, literals, keywords, operators, formatter, grammar source |
| 02 | [Types](02-types.md) | Primitives, structs, enums, unions, arrays, slices, strings, pointers, optionals, tuples, aliases, casts |
| 03 | [Values and bindings](03-values-and-bindings.md) | Variables, constants, scope, shadowing, initialization |
| 04 | [Control flow](04-control-flow.md) | Conditionals, switch, loops, break/continue, return, **defer**/**errdefer** |
| 05 | [Functions](05-functions.md) | Parameters, returns, closures, recursion, methods, variadics |
| 06 | [Errors](06-errors.md) | Error values, propagation, handling, panics, asserts |
| 07 | [Memory](07-memory.md) | Allocators, stack vs heap, deallocation, pointer rules, layout |
| 08 | [Modules and packages](08-modules-and-packages.md) | Imports, visibility, namespacing, package manager, versioning |
| 09 | [Standard library](09-standard-library.md) | Collections, text, I/O, math, time, allocators, OS, formatting |
| 10 | [Concurrency](10-concurrency.md) | Threads, synchronization, atomics, message passing |
| 12 | [Compilation](12-compilation.md) | Type checker, IR, codegen, optimization, cross-compilation, incremental builds |
| 13 | [Metaprogramming](13-metaprogramming.md) | Compile-time evaluation, intrinsics, conditional compilation |
| 14 | [Tooling](14-tooling.md) | CLI, test framework, debugger, language server, docs, linter |
| 15 | [Diagnostics](15-diagnostics.md) | Message format, codes, fixes, machine-readable output, warnings |
| 16 | [Safety](16-safety.md) | Bounds checks, overflow, undefined behavior, uninitialized memory |
| 17 | [Runtime](17-runtime.md) | Entry point, startup, exit codes, panics, arguments, environment |
| 18 | [Specification and ecosystem](18-specification-and-ecosystem.md) | Spec, grammar, examples, editor support, compatibility policy |


## Settled so far

Everything else is **Proposed**. These have been decided and are marked
**Accepted** in their document:

| Date | Decision | Where |
| --- | --- | --- |
| 2026-12-19 | Statements end at newlines; no semicolons | [01](01-syntax-and-grammar.md) D-SYN-2 |
| 2026-12-19 | Source is UTF-8, no BOM; LF/CRLF accepted; invalid UTF-8 is an error | [01](01-syntax-and-grammar.md) D-SYN-1 |
| 2026-12-20 | D-ECO-7 deprecation: warning window, actionable migration guidance; pre-1.0 minor release lifetime, post-1.0 edition-boundary removal, @deprecated(msg) warning code W0xxx, scoped suppression | [18](18-specification-and-ecosystem.md) D-ECO-7 |
| 2026-12-20 | D-ECO-8 editor support: tree-sitter-nyx grammar, official LSP server (`nyx lsp`), and reference VS Code extension; community editors load tree-sitter-nyx and wire LSP client to nyx lsp | [18](18-specification-and-ecosystem.md) D-ECO-8 |
| 2026-12-20 | D-ECO-9 governance: small rotating team, public decision log, RFC-style proposals, supermajority voting | [18](18-specification-and-ecosystem.md) D-ECO-9 |
| 2026-12-19 | Nestable block comments; `///` line docs and `/** */` JSDoc blocks with checked types in tags | [01](01-syntax-and-grammar.md) D-SYN-3 |
| 2026-12-19 | Literals: hex floats kept, no numeric suffixes, multiline strings as raw triple-backtick fences | [01](01-syntax-and-grammar.md) D-SYN-4 |
| 2026-12-19 | Keywords frozen; removed `let`, `union`, `import`, `loop`, `as`, `distinct`, `undefined`; `import()` builtin, Go `T(x)` conversions, TS <code>&#124;</code> unions, contextual `test`; `unsafe` is a block | [01](01-syntax-and-grammar.md) D-SYN-5, [11](11-systems-access.md) D-SYS-8, [16](16-safety.md) D-SAF-6 |
| 2026-12-19 | Integer overflow panics in debug/release-safe; wrapping (`+%`, `-%`, `*%`) and saturating (<code>+&#124;</code>, <code>-&#124;</code>, <code>*&#124;</code>) operators explicit; `release-fast` wraps; division by zero and oversized shifts always panic | [16](16-safety.md) D-SAF-2 |
| 2026-12-19 | Operator precedence table locked; `%` is remainder (matching C/hardware), `?` is postfix error propagation, `=` is statement-only | [01](01-syntax-and-grammar.md) D-SYN-6 |
| 2026-12-19 | Formatter contract canonical and non-configurable (gofmt model); 4-space indent, 100-column soft limit, one statement per line, no alignment | [01](01-syntax-and-grammar.md) D-SYN-7 |
| 2026-12-19 | Blocks are expressions: `if` and `switch` yield values when every branch/arm produces a value | [01](01-syntax-and-grammar.md) Q-SYN-2 closed; [04](04-control-flow.md) D-CTL-1, D-CTL-2 accepted |
| 2026-12-19 | Errors are values; no `try`/`catch`; `?` propagates; `@is_error` checks with type narrowing; closed error sets are a special kind of enum (`error enum`) — superseded 2026-12-20 by D-ERR-7, D-ERR-8 | [06](06-errors.md) D-ERR-1, D-ERR-2, D-ERR-3 |
| 2026-12-20 | `?` and `return` disallowed inside `defer` blocks with compile-time error; errors during cleanup handled explicitly inline via `_ = expr`, `catch`, or deliberate trap | [06](06-errors.md) D-ERR-9 |
| 2026-12-20 | Error values cross threads by value with deterministic program-wide unique tag IDs assigned at compile/link time; no thread-local state or destructors | [06](06-errors.md) D-ERR-10 |
| 2026-12-20 | Explicit conversion forms only between T E and QT; expr catch null expr.ok and opt orelse return MyError opt.okOr(MyError); no implicit coercion | [06](06-errors.md) D-ERR-11 |
| 2026-12-20 | Internal error tag integers opaque and ABI-unstable; FFI uses explicit integer-backed error enums (`error(i32)` / `#[repr(i32)]`) with boundary conversion | [06](06-errors.md) D-ERR-12 |
| 2026-12-20 | `panic("message")` aborts the current task; a panic is not recoverable and cannot be caught. By default the runtime unwinds, running `defer`s and printing a stack trace; a `panic=abort` build option skips unwinding. | [06](06-errors.md) D-ERR-4 |
| 2026-12-20 | `assert(cond, "msg")` panics when false, compiled out in `--release-fast`; `assert_always(cond, "msg")` panics when false, never compiled out; `debug_assert(cond, "msg")` alias for `assert`. | [06](06-errors.md) D-ERR-5 |
| 2026-12-20 | Errors carry only a tag by default; richer context opt-in via `error.Context()`. | [06](06-errors.md) D-ERR-6 |
| 2026-12-20 | Manual memory managed by the programmer through explicit allocators; no GC, no borrow checker; leaks/dangling possible; structure rather than proof | [07](07-memory.md) D-MEM-1 |
| 2026-12-20 | An allocator is a value with a vtable; functions that allocate take an Allocator parameter explicitly; allocation dependency visible in signatures | [07](07-memory.md) D-MEM-2 |
| 2026-12-20 | `dealloc via defer; no destructors in v0; defer composes with error returns; runs on every exit path | [07](07-memory.md) D-MEM-4 |
| 2026-12-20 | `*T` cannot be offset; `[*]T` can. Nullability only through `?*T`. No aliasing enforcement; two mutable pointers to same memory are legal | [07](07-memory.md) D-MEM-5 |
| 2026-12-20 | Layout attributes `#[align(n)]`, `#[packed]`, `#[c]` plus layout intrinsics `@size_of`, `@align_of`, `@offset_of` | [07](07-memory.md) D-MEM-6 |
| 2026-12-20 | Four std allocators (`page`, `region`, `fixed`, `debug`) plus a unified `Allocator` interface; regions first-class for immortal allocations; general-purpose allocator deferred | [07](07-memory.md) D-MEM-7 |
| 2026-12-19 | Every allocation is initialized before it is returned; no uninitialized allocation path, no `@undefined` | [07](07-memory.md) D-MEM-8 |
| 2026-12-20 | No `move` keyword or Rust-style affine move semantics; values copied by value; closures capture explicitly; ownership transfer at API boundaries via debug-poisoned handles | [07](07-memory.md) D-MEM-9 |
| 2026-12-20 | Allocators return an error union (e.g., OutOfMemory, InvalidAlignment) on failure; integrates with postfix `?`; never optional, always an error union | [07](07-memory.md) D-MEM-10 |
| 2026-12-20 | `defer` executes after the return expression is evaluated into the return slot, then runs before control returns to the caller | [07](07-memory.md) D-MEM-11 |
| 2026-12-20 | Split freestanding core from `std` via explicit allocator passing; `--no-std` or bare-metal triples compile against core with zero heap dependency | [07](07-memory.md) D-MEM-12 |
| 2026-12-20 | Debug builds poison freed memory (0xAA / 0xDD) and invalidate allocation metadata/generations; dangling references fail loudly | [07](07-memory.md) D-MEM-13 |
| 2026-12-20 | Regions are explicit values cleaned up via `defer`; compile-time escape checks prevent region-allocated pointers/slices from escaping | [07](07-memory.md) D-MEM-14 |
| 2026-12-20 | Zero UB in safe code; UB confined to explicit `unsafe` / FFI boundaries; safe-code UB is a mandatory soundness fix | [16](16-safety.md) D-SAF-7 |
| 2026-12-20 | Lossy/narrowing/sign-changing conversions require explicit `@intCast` with default trap on overflow/underflow; lossless widening coerces cleanly | [16](16-safety.md) D-SAF-8 |
| 2026-12-20 | LLVM stack probes plus OS guard pages on hosted targets; opt-in stack-depth checks on MMU-less no_std targets | [16](16-safety.md) D-SAF-9 |
| 2026-12-20 | `release-fast` strips `debug_assert` and debug instrumentation but retains soundness-critical checks (bounds, tag/null, `@intCast`) unless statically proven redundant | [16](16-safety.md) D-SAF-10 |
| 2026-12-20 | `assert` active in all modes including `release-fast`; `debug_assert` stripped in `release-fast`; soundness-critical std checks use `assert` | [16](16-safety.md) D-SAF-11 |
| 2026-12-20 | Every `.nyx` file is a module named after the file; a directory with a manifest is a package; entry module is `src/main.nyx` for executables and `src/lib.nyx` for libraries | [08](08-modules-and-packages.md) D-MOD-1 |
| 2026-12-20 | `import("path")` is a compiler intrinsic taking a string literal; resolves to a module type (glorified struct of exported names); import at module scope only | [08](08-modules-and-packages.md) D-MOD-2 |
| 2026-12-20 | Everything private by default; `pub` for public; `pub(package)` for package-private | [08](08-modules-and-packages.md) D-MOD-3 |
| 2026-12-20 | `@import("path")` is a compiler intrinsic; yields a module value; qualified by import binding name; no glob, no shadowing; file scope only | [08](08-modules-and-packages.md) D-MOD-4 |
| 2026-12-20 | nyx.toml manifest; nyx.lock records resolution with content hashes; build offline; @import resolves against declared dependencies or relative paths; deterministic resolution | [08](08-modules-and-packages.md) D-MOD-5 |
| 2026-12-20 | Full SemVer 2.0.0 (X.Y.Z[-prerelease][+build]); pre-1.0 rules: 0.x.y minor bumps breaking, patch bumps compatible; 0.0.z every patch breaking; opt-in pre-releases never auto-selected; build metadata immutable per tuple, lockfiles verify via content hashes; separate language editions from package versions; yanked versions excluded from fresh resolution but resolvable from lockfiles with warning | [08](08-modules-and-packages.md) D-MOD-6 |
| 2026-12-20 | Package layout: src/ only required; every file in src/ is a leaf package; name from nyx.toml; executables have src/main.nyx; tests live next to code in *_test.nyx; import cycles are compile error; examples compiled by --examples; vendor/ committed, build/ not | [08](08-modules-and-packages.md) D-MOD-7 |
| 2026-12-20 | Single-file programs: nyx run file.nyx / nyx build file.nyx with no manifest; same rules as packages; std-only imports; single file compiled; output to cache; target host + --target override; #! line allowed | [08](08-modules-and-packages.md) D-MOD-8 |
| 2026-12-20 | Git URLs + content-addressed tarballs in v0.1, adding an official central index (`pkg.nyx-lang.org`) for 1.0, backed by SHA-256 lockfile hashes (D-MOD-6) and local `vendor/` mirrors (D-ECO-3) | [08](08-modules-and-packages.md) D-MOD-9 |
| 2026-12-20 | Allowed — each package has an isolated root namespace. Imports always qualify through the consumer's local dependency alias in `nyx.toml` (`dep_a.net.Socket` vs. `dep_b.net.Socket`). Duplicate dependency aliases in the same manifest fail with a compile-time manifest error (E00xx) | [08](08-modules-and-packages.md) D-MOD-10 |
| 2026-12-20 | Supported in `nyx.toml` via target predicates (`[target.'cfg(os = "linux")'.dependencies]`) evaluated against the active target description (D-CMP-5). Lockfiles resolve and pin all target branches in a single unified lockfile. | [08](08-modules-and-packages.md) D-MOD-11 |
| 2026-12-20 | No arbitrary `build.nyx` script execution during builds. Keep `nyx.toml` declarative: code generation and asset embedding use sandboxed comptime (Q-MET-3), and native linking uses declarative manifest fields (`[native]` / system library specs) or checked-in bindings. | [08](08-modules-and-packages.md) D-MOD-12 |
| 2026-12-20 | Package cycles are a hard error (strict package DAG per D-MOD-1). Within a single package, mutually recursive types and functions across modules are allowed (D-FUN-4), while circular comptime constant dependencies fail with a cycle trace (D-DIA-1). | [08](08-modules-and-packages.md) D-MOD-13 |
| 2026-12-20 | `--freestanding` (and bare-metal target triples in D-CMP-5) links against core only (D-MEM-12), omits the hosted `_start` runtime stub and argv/env setup, and lets user code export its own raw entry symbol (e.g., `export fn _start() callconv(.naked) noreturn`) | [17](17-runtime.md) D-RUN-1 |
| 2026-12-20 | Diagnostic output: human-readable terminal rendering by default (severity[CODE]: summary, caret spans, note/help labels, color-independent); --message-format=json emits streaming NDJSON with versioned schema, exact spans (byte offsets, 1-based line/column, is_primary, label), structured edit applicability tags, deterministic ordering | [15](15-diagnostics.md) D-DIA-1 |
| 2026-12-20 | Stable non-reused diagnostic codes, grouped into 4-digit ranges (E00xx CLI/manifest, E01xx lexer/parser, E02xx modules, E03xx types, E04xx safety, E05xx MIR/lowering/FFI) with reserved E90xx+ overflow blocks; nyx explain documents each code offline; W = probable bug in valid code, L = style/idiom guidance; retired codes stay in the registry as Retired | [15](15-diagnostics.md) D-DIA-2 |
| 2026-12-20 | Suggestions and fixes: nyx fix applies semantics-preserving machine-applicable replacement spans; nyx fix --dry-run previews; "maybe-incorrect" skipped by default (opt in via --allow-maybe-incorrect); "has-placeholders" never applied; atomic non-overlapping multi-span edits with conflict detection and reporting; bounded fixpoint loop (up to ~5 passes); edits restricted to workspace-owned source files; refuses uncommitted VCS changes without --allow-dirty | [15](15-diagnostics.md) D-DIA-3 |
| 2026-12-20 | Machine-readable output: --message-format=json emits streaming NDJSON with versioned schema ("schema": 1); full structured spans including end_line/end_column; edits array inside level: "help" children; stdout purity; single canonical definition cross-referenced from D-DIA-1 | [15](15-diagnostics.md) D-DIA-4 |
| 2026-12-20 | Spans: byte-offset per-token spans with file_id, half-open [start,end) intervals, Span.dummy sentinel, HIR/MIR propagation, nyx fix guard; exact spans for JSON, note: lines for secondary spans in human output | [15](15-diagnostics.md) D-DIA-5 |
| 2026-12-20 | Warning policy: warnings on by default for unused variables, unreachable code, and unused import bindings; -Werror promotes warnings to errors; -Wno-<name> disables specific warnings; @allow(unused) suppresses specific warnings; new warnings ship in preview set for one release before default-on | [15](15-diagnostics.md) D-DIA-6 |
| 2026-12-20 | Limits: default 20 cap via --error-limit; --error-limit=0 means unlimited; warnings/lints excluded unless promoted; --color={auto,always,never} with CLI>--color>NO_COLOR>CLICOLOR_FORCE>TTY precedence; JSON never embeds ANSI; exit codes 0/1/2 | [15](15-diagnostics.md) D-DIA-7 |
| 2026-12-20 | Standard packages use short lowercase names imported by plain path; nested slash-separated paths allowed; only leaf paths importable; standard root names reserved; relative file imports start with ./ or ../ | [09](09-standard-library.md) D-STD-1 |
| 2026-12-19 | `const` is a runtime immutable binding by default; `comptime const` is a true compile-time constant; `var` is mutable; no `val` keyword | [03](03-values-and-bindings.md) D-VAL-2, D-VAL-1 |
| 2026-12-20 | Concrete container types shipped in v0: Bytes, String, IntList, PtrList, StrMap; each takes an Allocator and exposes deinit; no global default allocator | [09](09-standard-library.md) D-STD-2 |
| 2026-12-20 | `str` is the immutable UTF-8 slice; `String` is growable; `string` package provides code point iteration, validation, ASCII case mapping, and search | [09](09-standard-library.md) D-STD-3 |
| 2026-12-20 | `std.fmt` uses brace placeholders, compile-time checked for literal strings; named placeholders bind to locals; positional takes argument tuple; non-literal strings runtime-checked | [09](09-standard-library.md) D-STD-4 |
| 2026-12-20 | `Reader`/`Writer` as nominal structs of function pointers mirroring `Allocator`; `std.io` provides buffered wrappers, read_all, write_all, std streams; no global print outside std.fmt; error set fixed | [09](09-standard-library.md) D-STD-5 |
| 2026-12-20 | Paths are `str`; `std.fs` provides file operations; errors are variants of `FsError`; paths not normalized implicitly | [09](09-standard-library.md) D-STD-6 |
| 2026-12-20 | std.math covers integer helpers, float functions, and constants; native Nyx libm port replaces linking libm | [09](09-standard-library.md) D-STD-7 |
| 2026-12-20 | `time` package provides `Instant` (monotonic), `Duration`, `Clock` for wall time, `DateTime` for UTC + explicit offset; no timezone database in v0 | [09](09-standard-library.md) D-STD-8 |
| 2026-12-19 | `defer`/`errdefer`: cleanup on block exit / error only (D-CTL-6) | [04](04-control-flow.md) D-CTL-6 |
| 2026-12-19 | Types are nominal by default; `type` aliases stay transparent; nominal wrappers are declarations | [02](02-types.md) D-TYP-13, D-TYP-11 |
| 2026-12-20 | Sized integers only: i8 i16 i32 i64, u8 u16 u32 u64, usize/isize; no int/number; integer literals type i32 unless inferred | [02](02-types.md) D-TYP-1 |
| 2026-12-20 | f32 and f64 only; no f16/f128; literals default to f64 but may infer f32 when target type is known and literal fits without loss; otherwise f64; no implicit conversions; f64→f32 narrowing requires explicit cast; v0 edge cases (NaN, ±Inf, -0.0) are specified | [02](02-types.md) D-TYP-2 |
| 2026-12-20 | Bool with exactly true/false, one byte; no implicit conversion to/from integers; no char type (reserved for C interop) | [02](02-types.md) D-TYP-3 |
| 2026-12-20 | Structs are nominal record types with fields in declaration order; layout deterministic per compilation (explicit attribute for C layout); copyable iff all fields copyable else move-only; all fields initialized at construction; fields public by default; recursive types require indirection | [02](02-types.md) D-TYP-4 |
| 2026-12-19 | Declaration syntax is `name: Type`; return type after a colon | [01](01-syntax-and-grammar.md) D-SYN-8 |
| 2026-12-20 | Enums are declared sum types: tag-only with backing integer or payloads; exhaustive switch narrowing; explicit discriminants; guaranteed layout per compilation | [02](02-types.md) D-TYP-5 |
| 2026-12-20 | Arrays, slices, many-pointers: 2 words for slice, 1 word for pointer; immutable via var binding; coerces from [N]T while storage live; []T→[*]T explicit unsafe | [02](02-types.md) D-TYP-6 |
| 2026-12-20 | Strings: str is immutable UTF-8 slice (pointer+byte length, no NUL); cstr for NUL-terminated C strings; String stdlib; UTF-8 validity at compile-time for literals, I/O/network/byte-slice boundaries; str byte-indexed, no code-point safety; cstr trailing NUL & no interior NUL; String→str view, mutations may alias/invalidate str slices | [02](02-types.md) D-TYP-7 |
| 2026-12-20 | Pointers non-nullable; nullability via ?*T / ?[*]T; ?*T uses zero bit for absence (same size as *T); no unwrap-by-default, explicit unwrap panics; optional slices/strings use tag; FFI NULL explicitly converted to null optional | [02](02-types.md) D-TYP-8 |
| 2026-12-20 | Optionals: ?T absent/null case; zero-bit for pointer types; elvis operator; tag-based for non-pointer; open questions on T or null sugar | [02](02-types.md) D-TYP-9 |
| 2026-12-20 | Casting rules: no implicit numeric conversions (including widening); only [N]T→[]T, T→?T, *T→?*T implicitly; all other conversions explicit Go-style T(x); @intCast/@truncate/@bitCast/@ptrCast intrinsics for pointers | [02](02-types.md) D-TYP-12 |
| 2026-12-20 | Unions: written with pipe, no union keyword (D-SYN-5); literal unions tag-only, record/payload unions directed to declared enum (Q-TYP-12); error unions separate built-in form with own layout and ? handling (D-ERR-7, D-ERR-8); narrowing via switch/if(x); assignment checked against member types; T or null and ?T equivalent | [02](02-types.md) D-TYP-16 |
| 2026-12-20 | Literal types: integer/string/boolean literals as types; compile-time valid only for literals; const literals keep type; var literals widen to str unless annotated; float literals excluded; integer literals carry sign/range bounds; switch exhaustiveness tied to D-TYP-16 | [02](02-types.md) D-TYP-17 |
| 2026-12-20 | No any, no unknown; top type disallowed; escape hatches are *anyopaque pointer and explicit unions; @type_info for compile-time reflection only | [02](02-types.md) D-TYP-18 |
| 2026-12-20 | Anonymous record types: inline record definitions; record literals use brace syntax without dot; fields in declaration order; layout deterministic per compilation; copyable iff all fields copyable else move-only; fields public by default; recursive types require indirection | [02](02-types.md) D-TYP-14 |
| 2026-12-19 | No generics in v0; containers are concrete | [02](02-types.md) D-TYP-21, [09](09-standard-library.md) D-STD-2, [13](13-metaprogramming.md) D-MET-2 |
| 2026-12-19 | When generics arrive, direction locked: `comptime` type parameters, not dedicated `[T]`/`<T>` syntax | [02](02-types.md) Q-TYP-1 closed; [13](13-metaprogramming.md) Q-MET-1 closed |
| 2026-12-20 | Unit type `void`; never type `never` (type of `return`, `panic`, `unreachable`); return types may be inferred, explicit annotations recommended | [02](02-types.md) Q-TYP-2 closed; [04](04-control-flow.md) D-CTL-5 |
| 2026-12-20 | std.os provides args(), env(), exit(), getenv(), process spawn, and signal handling (later addition); std.os assumes platform; arguments are OsString; conversion to str is explicit and error on invalid UTF-8; lossy conversion is separate; functions take allocator or caller buffer; no implicit allocation; signal handling and process spawn deferred | [09](09-standard-library.md) D-STD-9 |
| 2026-12-20 | Two loop forms: range-for `for i in 0..n`, iterator-for `for x in c`, pre-test `while`; no three-clause `for`; unbounded loop `while true` | [04](04-control-flow.md) D-CTL-3 |
| 2026-12-20 | Labeled `break :outer`/`continue :outer` with colon labels; `break result` carries a value out of `while true` | [04](04-control-flow.md) D-CTL-4 |
| 2026-12-20 | Unreachable code flagged: warning in debug builds, error when provable without flow analysis | [04](04-control-flow.md) D-CTL-7 |
| 2026-12-20 | Error union is <code>T &#124; error</code> (narrow form <code>T &#124; ErrorEnum</code>); `error` is a universal first-class type usable anywhere a type is; error enums are `enum(error) Name { ... }`, closed, tags assignable to `error`; `?` and `@is_error` unchanged (supersedes D-ERR-1, D-ERR-2) | [06](06-errors.md) D-ERR-7, D-ERR-8 |
| 2026-12-19 | Local inference only: variable bindings and return types may infer; function parameters must be annotated; no cross-function inference | [02](02-types.md) Q-TYP-3 closed |
| 2026-12-19 | Slices and arrays are distinct types; array→slice implicit coercion, slice→array checked cast | [02](02-types.md) Q-TYP-4 closed |
| 2026-12-19 | `str` is a builtin type (immutable UTF-8 slice); string literals work before `std` import | [02](02-types.md) Q-TYP-5 closed |
| 2026-12-19 | Optional fields and `?T` share representation (tag-based); no packed encoding | [02](02-types.md) Q-TYP-6 closed |
| 2026-12-19 | Function types are invariant; no variance rules; assignability requires exact match | [02](02-types.md) Q-TYP-7 closed |
| 2026-12-19 | <code>T &#124; null</code> allowed as alternative spelling of `?T`; `?T` preferred | [02](02-types.md) Q-TYP-8 closed |
| 2026-12-19 | Literal types are not allowed as struct field types; use an `enum` declaration | [02](02-types.md) Q-TYP-9 closed |
| 2026-12-19 | Unions of records/payload enums not allowed as discriminated unions; use declared enum | [02](02-types.md) Q-TYP-12 closed |
| 2026-12-19 | Conversion `T(x)` uses separate type/value namespaces; callables need bind-first | [02](02-types.md) Q-TYP-13 closed |
| 2026-12-19 | Vision foundations: systems language, no GC, no borrow checker, OCaml compiler, self-host later, cross-platform from day 1, compile-only | [00](00-vision.md) D-VIS-1, 8, 9 |
| 2026-12-19 | Pillars, non-goals, audience; C is a guest, not the host | [00](00-vision.md) D-VIS-2, 3, 4, 6 |
| 2026-12-19 | Explicit allocators plus first-class region-based memory | [00](00-vision.md) D-VIS-5, [07](07-memory.md) D-MEM-7 |
| 2026-12-19 | Interfaces unified with structs/records; no class inheritance; interface surface closed (D-TYP-19) | [00](00-vision.md) D-VIS-7, [02](02-types.md) D-TYP-19 |
| 2026-12-19 | No source-compatibility promise before 1.0 | [00](00-vision.md) D-VIS-10 |
| 2026-12-20 | Lightweight tasks: OS threads multiplexed over work-stealing pool with integrated netpoller; no async/await; blocking operations park tasks without blocking OS threads; allocation never parks while holding lock; blocking foreign calls run without stalling other tasks; scoped borrowing deferred with borrow tracking; debug allocators detect cross-thread double frees and wrong-allocator frees | [10](10-concurrency.md) D-CON-1 |
| 2026-12-19 | Turing-completeness proof is a self-hosted compiler | [00](00-vision.md) Q-VIS-8, D-VIS-1 |
| 2026-12-20 | Mutex, RwLock, Condvar, Once, Semaphore, WaitGroup; locks are values not globals; no lock poisoning | [10](10-concurrency.md) D-CON-3 |
| 2026-12-20 | atomic package: AtomicBool, AtomicU8, AtomicU32, AtomicU64, AtomicUsize, AtomicI32, AtomicI64, AtomicIsize, AtomicPtr; separate types no size parameter; orderings required argument, invalid are compile errors; shared atomics in explicit/static memory | [10](10-concurrency.md) D-CON-4 |
| 2026-12-20 | Concrete channels: Channel (word-sized values) and BytesChannel (byte messages) with send/recv/try_send/try_recv/close; select deferred; typed channel for arbitrary T arrives with generics | [10](10-concurrency.md) D-CON-5 |
| 2026-12-20 | UB: concurrent unsynchronized read-write; no Send/Sync enforcement in v0; existing array/slice syntax constrains sharing; documented rule, linter warns on obvious cases; debug allocator race detector deferred | [10](10-concurrency.md) D-CON-6 |
| 2026-12-20 | `#[thread_local] var` at module scope; TLS mechanism; no TLS destructors; explicit registry if needed later | [10](10-concurrency.md) D-CON-7 |
| 2026-12-20 | `fn` is the only function keyword; return type after the parameter list (`fn f(a: i32): i32`); return type may be omitted via Q-TYP-2 inference | [05](05-functions.md) D-FUN-1 |
| 2026-12-20 | Lightweight tasks: OS threads multiplexed over work-stealing pool with integrated netpoller; no async/await; blocking operations park tasks without blocking OS threads; allocation never parks while holding lock; blocking foreign calls run without stalling other tasks; scoped borrowing deferred with borrow tracking; debug allocators detect cross-thread double frees and wrong-allocator frees | [10](10-concurrency.md) D-CON-8 |
| 2026-12-20 | Mutex, RwLock, Condvar, Once, Semaphore, WaitGroup; locks are values not globals; no lock poisoning | [10](10-concurrency.md) D-CON-9 |
| 2026-12-20 | atomic package: AtomicBool, AtomicU8, AtomicU32, AtomicU64, AtomicUsize, AtomicI32, AtomicI64, AtomicIsize, AtomicPtr; separate types no size parameter; orderings required argument, invalid are compile errors; shared atomics in explicit/static memory | [10](10-concurrency.md) D-CON-10 |
| 2026-12-20 | Concrete channels: Channel (word-sized values) and BytesChannel (byte messages) with send/recv/try_send/try_recv/close; select deferred; typed channel for arbitrary T arrives with generics | [10](10-concurrency.md) D-CON-11 |
| 2026-12-20 | UB: concurrent unsynchronized read-write; no Send/Sync enforcement in v0; existing array/slice syntax constrains sharing; documented rule, linter warns on obvious cases; debug allocator race detector deferred | [10](10-concurrency.md) D-CON-12 |
| 2026-12-20 | `#[thread_local] var` at module scope; TLS mechanism; no TLS destructors; explicit registry if needed later | [10](10-concurrency.md) D-CON-13 |
| 2026-12-20 | Parameters are immutable; by value plus explicit `*T`; no defaults or named args; parameter aliasing legal (not UB), by-value args are snapshots; `const *T` and `#[noalias]` deferred | [05](05-functions.md) D-FUN-2 |
| 2026-12-20 | Expressions evaluate left to right, each subexpression once; args left to right; short-circuit <code>&amp;&amp;</code>/<code>&#124;&#124;</code>; `if`/`switch` evaluate only the selected arm; assignment/compound assignment evaluates the LHS location (including its bounds check) first, then RHS; `recv.method()` receiver is the first argument | [01](01-syntax-and-grammar.md) D-SYN-9 |
| 2026-12-20 | Multiple returns are tuples; tuples share bracket syntax with arrays (`[i32, i32]` type, `[7, 3]` literal, `[q, r]` destructuring, expected type disambiguates); without expected type `[7, "a"]` defaults to tuple; `[x]` is a 1-tuple; `.k` out of bounds is a compile-time error; no 0-tuples (void is separate); copyability follows elements; `[a, b] = pair` cannot outlive/alias invalidated storage; no allocation; no named returns or out-params | [05](05-functions.md) D-FUN-3, [02](02-types.md) D-TYP-10 |
| 2026-12-20 | Function types are <code>fn(i32): i32</code>; function values are plain pointers or closures; captures by value only; allocator required in brackets <code>fn[name]</code> when capturing, no allocator otherwise, no implicit allocation; <code>&name</code> reference capture rejected (supersedes D-FUN-4) | [05](05-functions.md) D-FUN-4 |
| 2026-12-20 | Recursion needs no annotation; TCO not guaranteed; `while true` recommended; opt-in lint for non-tail recursion deferred to post-v0 | [05](05-functions.md) D-FUN-5 |
| 2026-12-20 | Methods are top-level functions with first param named `self`; no `impl`, no receiver clause, no inheritance; `p.len()` sugar for `len(&p)`; `self` naming and pointer/temporary receiver rules deferred to Q-FUN-6 | [05](05-functions.md) D-FUN-6 |
| 2026-12-20 | Require an explicit `main` entry point for executable builds; no top-level executable statements; module scope is purely declarative | [01](01-syntax-and-grammar.md) D-SYN-5 |
| 2026-12-20 | 100 characters as canonical `nyx fmt` target width; 4-space indent, one statement per line | [01](01-syntax-and-grammar.md) D-SYN-6 |
| 2026-12-20 | Irrefutable-only patterns in bare/`var` bindings: identifiers, `_`, tuple destructuring `[a, b]`, single-variant struct destructuring; refutable patterns restricted to `switch`/`if`/`while` | [03](03-values-and-bindings.md) D-VAL-2 |
| 2026-12-20 | No function-local mutable static storage; only compile-time `const` inside functions; persistent mutable state explicit at module scope | [03](03-values-and-bindings.md) D-VAL-4 |
| 2026-12-20 | No `inline` keyword; `@inline(.always)` / `@inline(.never)` attributes as backend-only hints with zero linkage side effects | [05](05-functions.md) D-FUN-2 |
| 2026-12-20 | `extern "C"` for platform C ABI; `#[callconv("sysv64")]`, `#[callconv("win64")]`, `#[callconv("stdcall")]`, `#[callconv("naked")]` validated against target triple | [05](05-functions.md) D-FUN-3 |
| 2026-12-20 | Order-independent top-level declarations; no C-style forward prototypes; bodyless declarations only for `extern` FFI functions | [05](05-functions.md) D-FUN-4 |
| 2026-12-20 | `self` by value allowed; receives copy of receiver; optional lint L0xxx for receivers >4 machine words | [05](05-functions.md) D-FUN-5 |
| 2026-12-20 | Receiver rules: single-step auto-ref / auto-deref between `T` and `*T`; no multi-hop deref chains; no implicit dynamic dispatch | [05](05-functions.md) D-FUN-6 |
| 2026-12-20 | Stages: source → lex → parse → resolve → typecheck → lower → optimize → codegen → link; each stage is a separate OCaml module with stable input/output type, enabling `nyx check` after typecheck and `nyx dump --ir` after lower | [12](12-compilation.md) D-CMP-1 |
| 2026-12-20 | IR: custom SSA-based IR with explicit basic blocks, typed values, no implicit memory model beyond loads and stores; textual dump format for tests and `nyx dump --ir`; QBE as IR for v0.1 | [12](12-compilation.md) D-CMP-2 |
| 2026-12-20 | LLVM as the v0.1 code-generation backend, fed by internal HIR/MIR; pinned major.minor LLVM version; one textual-IR emission boundary (.ll) with CI verification; lowering owns data layout, calling conventions, cstr/pointer boundaries; explicit runtime checks for bounds/overflow/div-by-zero/non-finite floats; no poison/undef propagation | [12](12-compilation.md) D-CMP-3 |
| 2026-12-20 | Optimization levels `-O0` (no optimization, debug info on), `-O1`, `-O2` (default for release), `-O3` (aggressive), `-Os` (size); selects a pass pipeline, does not change program semantics | [12](12-compilation.md) D-CMP-4 |
| 2026-12-20 | Cross-compilation: targets are triples (`x86_64-linux-gnu`, `aarch64-linux-gnu`, `x86_64-windows-msvc`); `nyx build --target` selects one; standard library compiled per target from source; no prebuilt target libraries in v0; linker must be target-matched (obj emission fallback); `--emit=obj` works without sysroot; usize/isize opaque in the type checker | [12](12-compilation.md) D-CMP-5 |
| 2026-12-20 | Build modes: `debug` (default), `release-safe` (`--release-safe`), `release-fast` (`--release-fast`), `release-small` (`--release-small`); safety checks and debug info as described in D-CMP-6 | [12](12-compilation.md) D-CMP-6 |
| 2026-12-20 | Incremental builds: per-module content hashing (recompile when source or dependency public interfaces change); cache in `.nyx-cache/`, keyed by compiler version, target, flags; `--force` for full rebuild; content hashes only, no timestamps | [12](12-compilation.md) D-CMP-7 |
| 2026-12-20 | Implementation language and bootstrap: OCaml through 1.0; self-hosted compiler framed as real-world scale/diagnostics/ergonomics benchmark (not Turing-completeness); host-OS portability required (D-CMP-5); LLVM boundary adhered (textual .ll/pinned bindings); std/test suites/CLI utilities written in nyx to dogfood ergonomics | [12](12-compilation.md) D-CMP-8 |
| 2026-12-20 | Tool commands are executable statements: `nyx build` compiles to bytecode, `nyx test` runs all tests, `nyx fmt` formats, `nyx run` executes a module as a script | [14](14-tooling.md) D-TOO-1 |
| 2026-12-20 | Exit codes: 0 success, 1 compilation or test failure, 2 usage error, 3 internal compiler error (ICE); test failures are 1 so CI treats did-not-build and tests-failed the same | [14](14-tooling.md) D-TOO-2 |
| 2026-12-20 | Built-in test framework: `nyx test` runs all tests in the project with a generated runner, parallel execution by default, per-test arena to isolate leaks | [14](14-tooling.md) D-TOO-3 |
| 2026-12-20 | Test output: human-readable by default with pass/fail per test and a summary; --message-format=json emits one object per test event with name, status, duration, and failure message | [14](14-tooling.md) D-TOO-4 |
| 2026-12-20 | DWARF debug info in debug and release-safe builds; consumed by gdb/lldb; nyx run --debug starts debugger if found; Nyx does not ship its own debugger | [14](14-tooling.md) D-TOO-5 |
| 2026-12-20 | LSP: nyx lsp over stdio, supporting diagnostics, formatting, hover, go-to-definition, find references, and rename in v0; completion deferred | [14](14-tooling.md) D-TOO-6 |
| 2026-12-20 | Editor support: tree-sitter grammar for syntax highlighting, LSP for semantics, VS Code extension as reference client | [14](14-tooling.md) D-TOO-7 |
| 2026-12-20 | Doc generation: /// comments extracted by nyx doc into HTML and JSON; cross-references resolved with warnings | [14](14-tooling.md) D-TOO-8 |
| 2026-12-20 | Lint rules: nyx lint runs fixed set of rules with IDs and allow/warn/deny levels; config override in nyx.toml; no custom rules or plugin API in v0 | [14](14-tooling.md) D-TOO-9 |

**Cursor:** `00-vision.md` locked (Q-VIS-7 explicitly deferred). Current file:
`02-types.md` (D-TYP-13 nominal typing locked; D-TYP-14 anonymous records;
Q-TYP-10 interfaces closed; Q-TYP-1 generics direction locked (`comptime`
type parameters); Q-TYP-2 unit/void/never locked with inference; Q-TYP-3
local inference locked; Q-TYP-4 slices/arrays distinct; Q-TYP-5 `str` builtin; Q-TYP-6 optional fields share representation; Q-TYP-7 function types invariant; Q-TYP-8 `T | null` equals `?T`; Q-TYP-9 no literal types in fields; Q-TYP-13 conversion disambiguation; done with Q-TYP.
`05-functions.md`: D-FUN-1, D-FUN-2, D-FUN-3 accepted (tuple returns,
bracket syntax shared with arrays); D-FUN-4 accepted (value capture only,
allocator `fn[name]` required when capturing, no `&` capture, no implicit
allocation). D-FUN-5 accepted (recursion, TCO not guaranteed, opt-in lint
deferred). D-FUN-6 accepted (methods; `p.len()` sugar, `self` naming and
receiver rules in Q-FUN-6). D-FUN-7 accepted (TypeScript rest-parameter syntax). All D-FUN decisions completed.
`15-diagnostics.md`: D-DIA-1 accepted (diagnostic output formats: human-readable terminal rendering by default and streaming NDJSON with versioned schema, deterministic ordering); D-DIA-2 accepted (stable non-reused codes, area ranges with E90xx+ overflow, W vs L boundary, retired-code registry, CI registry completeness); D-DIA-3 accepted (`nyx fix` auto-applies semantics-preserving patches; maybe-incorrect skipped by default; `has-placeholders` never applied even with --allow-maybe-incorrect; atomic non-overlapping multi-span edits; --allow-dirty for VCS changes); D-DIA-4 accepted (`--message-format=json` streaming NDJSON `"schema": 1`; full structured spans including `end_line`/`end_column`; `edits` array inside `level: "help"` children; stdout purity; single canonical definition cross-referenced from D-DIA-1); D-DIA-5 accepted (spans: byte-offset per-token spans with file_id, half-open [start,end) intervals, Span.dummy sentinel, HIR/MIR propagation, nyx fix guard; exact spans for JSON, note: lines for secondary spans in human output); D-DIA-6 accepted (warning policy: warnings on by default for unused variables, unreachable code, unused import bindings; -Werror promotes warnings to errors; -Wno-<name> disables specific warnings; @allow(unused) suppresses specific warnings; new warnings ship in preview set for one release before default-on); D-DIA-7 accepted (error limit 20; unlimited 0; color auto-detect; exit codes 0/1/2; JSON no ANSI) |, D-ECO-1 accepted (normative/informative split, MUST/SHOULD/MAY discipline, conformance tests, changelog with edition tagging); D-ECO-2 accepted (EBNF + precedence table, CI verification of tree-sitter grammar); D-ECO-3 accepted (dual-mode execution, zero warnings, deterministic output, external consumer visibility, CI verification); D-ECO-4 accepted (reference implementation; versioned compiler; spec overrides) |`04-control-flow.md`: D-CTL-3 accepted (two loop forms, no three-clause `for`);, D-ECO-5 accepted (0.x iteration freedom, 1.0 compatibility boundary, edition model, compiler semver independent, soundness-bugfix exceptions) || 2026-12-20 | D-ECO-3 examples corpus: dual-mode execution, zero warnings, deterministic output, external consumer visibility, CI verification | [18](18-specification-and-ecosystem.md) D-ECO-3 |

| 2026-12-20 | Reference implementation: OCaml compiler versioned; spec overrides implementation; includes source, test harness, cross-target support | [18](18-specification-and-ecosystem.md) D-ECO-4 |

| 2026-12-20 | D-ECO-5 language versions: 0.x iteration freedom, 1.0 compatibility boundary, edition model, compiler semver independent, soundness-bugfix exceptions | [18](18-specification-and-ecosystem.md) D-ECO-5 |D-CTL-4 accepted (labeled `break`/`continue`); D-CTL-5 accepted (return, return
expr, inferred return type, no return in defer); D-CTL-6 accepted (`defer`/`errdefer`);
D-CTL-7 accepted (unreachable code flagged), D-ECO-9 accepted (small rotating team, public decision log, RFC-style proposals, supermajority voting).
| 2026-12-20 | D-CTL-8 accepted (runtime semantics of `unreachable` with Option A defer unwinding; panic=unwind default, panic=abort skips defer) | [04](04-control-flow.md) D-CTL-8 |
`01-syntax-and-grammar.md`: D-SYN-9 accepted (left-to-right evaluation);
D-SYN-8 stale `const` wording fixed; error-union/enum examples updated.
`02-types.md`: D-TYP-10 syntax updated to brackets (D-TYP-6 note amended);
`03-values-and-bindings.md` D-VAL-6 example updated to `[a, b] = pair`.
`06-errors.md`: D-ERR-1 and D-ERR-2 superseded by D-ERR-7 (error union
`T | error`, narrow `T | ErrorEnum`, universal first-class `error` type usable
anywhere) and D-ERR-8 (`enum(error) Name {}`, closed, tags assignable to
`error`); D-ERR-3 amended, ripple references updated.
`03-values-and-bindings.md`: Q-VAL-1 closed (defer/errdefer per D-CTL-6).
`07-memory.md`: D-MEM-1 accepted, D-MEM-2 accepted, D-MEM-3 rejected,
D-MEM-4 accepted, D-MEM-5 accepted, D-MEM-6 accepted, D-MEM-7 accepted,
D-MEM-8 accepted.
`12-compilation.md`: D-CMP-1 through D-CMP-8 accepted (stages, IR, LLVM backend, optimization levels, cross-compilation, build modes, incremental builds, implementation language) |

## Known gaps in the outline

These are not covered by any document yet. Each is large enough to deserve its
own section rather than a footnote:

- **Generics / parametric polymorphism.** Decided *against* for v0 (D-TYP-21);
  if they return, the direction is locked (Q-TYP-1): `comptime` type
  parameters, not dedicated syntax.
- **Traits / interfaces / type classes.** Interfaces are unified with structs
  and records ([00](00-vision.md) D-VIS-7, [02](02-types.md) D-TYP-13); with
  types nominal by default (D-TYP-13), interfaces are nominal vtable structs
  and satisfaction is explicit construction ([02](02-types.md) D-TYP-19);
  Q-TYP-10 is closed.
- **Pattern matching.** Defined via `switch` with patterns in
  [`04-control-flow.md`](04-control-flow.md) (D-CTL-2, amended 2026-12-20).
  Supports literal, range, tag-only, and payload patterns with comma-separated
  bindings (`|x, y, z|`), optional `=>` separator, guard clauses, and
  exhaustiveness checking. No separate `match` construct.
- **Operator overloading / implicit conversions.** Decided *against* as part of
  the no-hidden-control-flow pillar ([00](00-vision.md)); no method named `+`,
  no implicit numeric widening.
- **Attributes / annotations.** Layout control, FFI markers, and intrinsics all
  need a surface syntax; it is not defined anywhere yet.
- **ABI and stability policy.** What is stable across compiler versions, and
  what C interop guarantees we make.
- **Embedding and scripting.** Whether Nyx can be called from C or OCaml as a
  library, and whether there is an interpreter mode.
- **Documentation comments.** Their syntax and extraction rules.
- **Build configuration.** `nyx.toml` is assumed in
  [08](08-modules-and-packages.md), but its schema is unwritten.

## Working process

1. Write the proposal down as a decision with a status of **Proposed**.
2. Argue it in the open questions of the same document, or in a decision record.
3. Ratify it by changing the status. Record the date and, if the decision
   changed during discussion, what changed.
4. If a later decision contradicts an accepted one, do not edit history:
   mark the old one **Superseded** and link the replacement.

The point of the exercise is that a reader six months from now can tell the
difference between "we chose this" and "someone typed this once".
