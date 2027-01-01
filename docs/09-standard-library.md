# 09 — Standard library

**Status:** Working draft. Nothing here is ratified.

Implementation note (2026-12-29): the freestanding core exists as
real VA packages under `stdlib/` (`mem` with the `mem.heap` allocators, `io`, `fmt`
helpers, `collections`, `math`, `time`, `string`). Collections are
`List(T)` and `Map(K, V)` type functions rather than the concrete
containers below, storage is `on_buf` or allocator-backed
(`in_frame` is not implemented), and the `fmt` print family stays
compiler-backed. See `docs/decisions/0077-stdlib-phase5-start.md`.

## Scope

What ships with the compiler, how it is organized, and what is in the first
release. The standard library is where a language's taste becomes visible, so
this document is as much about what is *not* included.

## Organization

### D-STD-1 — Namespaces and naming

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Standard packages use short lowercase names imported by plain path (@import("mem")). Nested paths are allowed, slash-separated (@import("encoding/json")). Nesting is organizational only, with no implicit access between parent and child. Only leaf paths are importable. A path is either a package or a folder, never both. Standard root names are reserved and cannot be declared as dependencies in va.toml. Relative file imports must start with ./ or ../. Anything else is a package path.

**Amended 2026-12-21: see D-CON-15.**

| Package | Contents |
| --- | --- |
| `builtin` | compile-time target/build constants (`builtin.os`, `builtin.arch`, `builtin.endian`, `builtin.ptr_bits`, `builtin.simd_bits`, `builtin.abi`, `builtin.optimize`, `builtin.target_name`) |
| `mem` | unified `Allocator` vtable, copy/set/zeroed, alignment, slice helpers, `size_of`, and the `mem.heap` allocators (`page`, `arena`, `fixed`, `debug`, `gpa`) |
| `fmt` | full formatting engine, compile-time checked format strings |
| `io` | unified `Reader`/`Writer` interfaces, adapters, buffered wrappers, combinators, sinks, stdio |
| `fs` | files, directories, paths, `io.Reader`/`io.Writer`-backed file operations |
| `math` | checked/wrapping/saturating integer operations, pure-VA floating-point functions, constants |
| `time` | instants, durations, clocks, full civil date/time, proleptic Gregorian calendar, IANA timezones |
| `os` | arguments, environment, exit (processes and signals deferred post-v0.1) |
| `collections` | `Bytes`, `String`, `IntList`, `IdList`, `StrMap` |
| `string` | UTF-8 validation, iteration, case, search |
| `thread` | OS threads, lexically bounded `scope`, `Channel` |
| `sync` | mutexes, rwlocks, condvars, atomics |
| `backdrop` | cancellation and deadlines via `Backdrop` views, `OwnedBackdrop`, `CancelSource`, and `BackdropError` (D-CON-15) |
| `testing` | test/benchmark framework, assertions, isolation, property helpers |
| `debug` | stack traces, panic diagnostics |

There is no `std` root namespace. Standard package names are reserved and cannot be declared as dependencies in `va.toml`. Naming: types are `PascalCase`, functions and variables `snake_case`, error tags `PascalCase`, constants `SCREAMING_CASE`.

### D-STD-2 — Concrete collections

**Accepted (user-ratified 2026-12-21, amended).** With no generics in v0 (D-TYP-21), VA ships a small set of concrete, type-safe containers in the `collections` module (D-STD-1, no `std.` root prefix): `Bytes`, `String`, `IntList`, `IdList`, and `StrMap`. Rather than forcing heap allocation for every dynamic container, each container unifies VA's three memory disciplines (D-MEM-14 and D-MEM-7) through explicit constructors — `in_frame()`, `on_buf(buf)`, and `init(alloc)` — with compile-time non-escaping views (D-MEM-14, D-SAF-12), `AllocError` error unions (D-MEM-10), and explicit `bytes <-> str` conversions.

| Type | Contents and guarantees |
| --- | --- |
| `Bytes` | Growable raw byte buffer (`u8`). Used directly by `collections` and standard-library I/O/formatting internals for internal byte buffers. |
| `String` | Growable UTF-8 text owning an internal `Bytes` buffer; enforces valid UTF-8 on construction/mutation and exposes valid `str` slices via `.as_str()`. |
| `IntList` | Growable list of `i64` values. |
| `IdList` | Growable list of `u32` handles/indices — a safe, data-oriented replacement for untyped pointer lists. |
| `StrMap` | Open-addressing map from `str` to `usize` for string interning and symbol tables, using a fixed internal hash function in v0 (custom hashers deferred until generics). |

**Three explicit storage modes (D-MEM-14 and D-MEM-7):**

- **`T.in_frame()`:** Allocates inside the active lexical/call-frame bump-arena (D-MEM-14). Reclaimed in $O(1)$ on frame exit (`deinit()` is a safe no-op); compile-time escape analysis prevents the container or its views from escaping the frame.
- **`T.on_buf(caller_slice)`:** Writes into caller-provided memory with zero OS or heap allocator calls (`deinit()` is a safe no-op). Returns `AllocError.OutOfMemory` if capacity is exceeded.
- **`T.init(alloc)`:** Allocates via an explicit `mem.Allocator` (D-MEM-7) for cross-frame lifetimes. The container stores its backing allocator/mode state internally so `defer c.deinit()` requires no duplicate allocator argument. There is no global default allocator.

**Fallible growth and D-MEM-10 error unions.** All capacity-growing operations (`push`, `append`, `insert`, `put`, `reserve`) return `void | AllocError` (or `T | AllocError`), never optional `?T`. `deinit()` and `clear()` are infallible (`void`).

**`Bytes`/`[]u8` ↔ `str`/`String` conversions (D-SAF-12 and D-MEM-14):**

- **`str` → `[]u8`/`Bytes` (infallible, always valid UTF-8):**
  - `s.as_bytes(): []const u8`: zero-copy read-only byte slice view inheriting `s`'s D-MEM-14 frame/borrow provenance.
  - `Bytes.from_str_in_frame(s)`, `Bytes.from_str_on_buf(buf, s)`, and `Bytes.from_str(alloc, s): Bytes | AllocError` (plus `b.append_str(s)`): copies UTF-8 bytes into an owned mutable `Bytes` buffer.
- **`[]u8`/`Bytes` → `str`/`String` (UTF-8 validated in safe code):**
  - `str.from_bytes(slice: []const u8): str | Utf8Error` and `b.as_str(): str | Utf8Error`: validates UTF-8 in $O(n)$ with zero allocation and returns a borrowed `str` slice pointing to the same backing memory, carrying the source's D-MEM-14 provenance.
  - `b.into_string(): String | Utf8Error`: consumes an owned `Bytes` value in-place with zero copy if valid UTF-8, preserving its backing mode (`in_frame`, `on_buf`, or `init(alloc)`).
  - `String.from_bytes_in_frame(slice)`, `String.from_bytes_on_buf(buf, slice)`, and `String.from_bytes(alloc, slice): String | (Utf8Error | AllocError)`: validates UTF-8 and copies into a newly owned `String`.
  - `String.from_bytes_lossy_*` variants: allocate an owned `String` replacing invalid UTF-8 sequences with U+FFFD (`\u{FFFD}`).
- **Unchecked `unsafe` fast path (D-SAF-12):** `unsafe str.from_bytes_unchecked(slice: []const u8): str` and `unsafe b.into_string_unchecked(): String` bypass UTF-8 validation when callers have externally verified UTF-8 invariants, confined strictly to `unsafe` blocks.

**No `*anyopaque` in safe `collections` (D-SAF-12).** `PtrList` with `*anyopaque` and unchecked casts is rejected from `collections` so safe code cannot forge pointers or violate type soundness. Any raw untyped pointer buffer belongs in `mem` using VA's raw pointer type (D-TYP-8 / D-SYS-5) with `unsafe` element access.

**View and slice lifetime safety (D-MEM-14 and decision 0081).** `String` owns its underlying `Bytes` buffer. Borrowed slice views (`.view()`, `.as_str()`, `.as_bytes()`) carry lexical/borrow provenance under D-MEM-14 escape analysis for frame memory. Heap ownership is still manual: using a view after `deinit()`, `into_string()`, or a capacity-mutating call is a contract violation that can corrupt memory, not something the compiler proves away.

**Post-v0 generic evolution.** When generics arrive post-v0, `Vec(T)`, `HashMap(K, V)`, and `Deque(T)` generalize this same three-mode (`in_frame` / `on_buf` / `init(alloc)`) architecture, and `Bytes`, `IntList`, `IdList`, and `StrMap` become standard type aliases or thin wrappers.

**Why.** This integrates `collections` natively with VA's lexical frame regions and caller-owned buffers (D-MEM-14), keeps container ergonomics clean without `Unmanaged` splits, guarantees UTF-8 soundness on `str`/`String` without hidden copies, and keeps the exact guarantee of decision 0081: checked operations panic, manual ownership is a contract.

**Costs.** Without v0 generics, element types outside `u8`, `i64`, `u32`, and `str -> usize` require either handle-indexed tables (`IdList`) or domain-specific structs until generics land.

**Alternatives.** Generic-looking containers implemented via ad-hoc compiler magic in v0. Rejected: violates D-TYP-21 and adds special-case compiler complexity. Heap-only Zig-style containers with `*anyopaque` `PtrList` and unchecked `.items` slice invalidation. Rejected: bypasses D-MEM-14 frame/caller-buffer allocation and introduces dangling-pointer and type-cast UB into safe code.

**Open sub-questions (resolved).** The standard library uses `Bytes` directly for internal buffers (yes). `StrMap` uses a fixed internal hash function in v0; custom hashers are deferred until generics.

### D-STD-3 — String library

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `str` is the immutable UTF-8 slice from the language. `String` is
the growable form. The `string` package provides iteration by code point, validation,
case mapping for ASCII, and search. Grapheme cluster segmentation and full
Unicode case mapping are out of scope for v0.

**Why.** Unicode is a deep well. Shipping UTF-8 correctness (validation,
iteration, slicing at boundaries) without shipping a full ICU replacement is
the right first release.

**Open sub-questions.** Does slicing a `str` at a non-boundary panic or
produce an error? (Proposal: panic, with `string.slice_bytes` for the
deliberate byte-level case.)

### D-STD-4 — Formatting

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; expanded by D-STD-10).** `fmt` uses brace placeholders, checked at compile time when
the format string is a literal:

```
fmt.println("{name} is {age} years old")
fmt.print("{x:08x}\n", [value])
```

Named placeholders bind to locals in scope; positional ones take an argument
tuple. A non-literal format string is a runtime-parsed, dynamically checked
form. D-STD-10 specifies the full v0.1 formatting engine: `io.Writer` streaming,
zero-alloc/buffer/frame/allocator targets, the complete format specifier
mini-language, pure-VA float/int formatting, `Formattable`, and structural
`{:?}`/`{:#?}` debug formatting.

**Why.** Compile-time checking of the common case removes the entire class of
format-string crashes while keeping dynamic formatting possible.

**Open sub-questions.** Is the argument tuple syntax (`[...]`) acceptable, or
should named-only formatting be the rule? (Closed: both accepted; named is the
documented default.)

### D-STD-5 — I/O

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; amended 2026-12-21 by D-STD-10).** `io.Reader` and `io.Writer` are concrete vtable interfaces (fat-pointer/vtable values matching `mem.Allocator`), not generic traits:

```
struct Reader {
    read: fn(self: *Reader, buf: []u8): usize | IoError  // 0 signals EOF
}
struct Writer {
    write: fn(self: *Writer, data: []const u8): usize | IoError
    flush: fn(self: *Writer): void | IoError
}
```

Every byte-oriented API across `io`, `fs`, `collections`, `fmt`, and user libraries accepts or exposes `io.Reader`/`io.Writer` directly. `io` provides in-memory adapters (`SliceReader`, `FixedWriter`, `Bytes`/`String` readers and writers), buffered wrappers (`BufReader`, `BufWriter`), runtime-retargetable `SwitchReader`/`SwitchWriter`, combinators (`MultiWriter`, `TeeReader`, `LimitReader`, `CountingReader`/`CountingWriter`), sinks and canonical sources (`io.sink()`, `io.empty()`, `io.zero()`), and streaming helpers (`read_all`, `read_exact`, `write_all`, `copy_buf`, `copy_in_frame`). `io.stdin`, `io.stdout`, and `io.stderr` are hosted-only; all other interfaces and adapters are available freestanding.

**Why.** Interface-by-vtable keeps the language free of traits and makes the I/O abstraction explicit and cheap, while a single concrete representation allows sources and destinations to be swapped, retargeted, fanned out, or mirrored without generics.

**Open sub-questions.** Resolved by D-STD-10: the error set is a fixed `IoError` (not generic), and all streaming helpers support zero-hidden-allocation operation over caller-provided or lexical-frame scratch buffers.

### D-STD-6 — Files and paths

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; amended 2026-12-21 by D-STD-10).** Paths are `str`. `fs` provides open/read/write/stat/remove/
rename, directory iteration, and `read_file`/`write_file` convenience
functions, exposing `io.Reader`/`io.Writer` and backed directly by OS kernel
APIs (D-CMP-3). Errors are variants of the error-set enum (`FsError.FileNotFound`,
`FsError.PermissionDenied`, ...). Paths are not normalized implicitly.

**Why.** Implicit normalization is where "works on my machine" comes from.

### D-STD-7 — Math

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `math` covers integer helpers (`abs`, `min`, `max`, `gcd`,
`pow` for integers), checked/wrapping/saturating integer operations, float functions (`sqrt`, `sin`, `cos`, `exp`, `log`,
`floor`, `ceil`, `round`, `fma`), and constants (`pi`, `e`, `inf`, `nan`).
Functions are generic over integer and float types where it makes sense.
Floating-point functions are implemented in pure VA / LLVM intrinsics with
no `libm` dependency (D-CMP-3).

**Open sub-questions.** Does `math` link libm, or does it require compiler
builtins? (Closed: VA writes its own libm port natively in VA.)

### D-STD-8 — Time

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20; amended 2026-12-21 by D-STD-10 to include full date, calendar, and timezone support).** The `time` package provides `Instant` (monotonic), `Duration`, hosted `Clock` for wall time, and full civil date/time (`Date`, `Time`, `DateTime`, `ZonedDateTime`), proleptic Gregorian calendar arithmetic, ISO-8601/RFC-3339 parsing and formatting, and IANA timezone support (`Tzdb` / `Zone`, `UTC`, fixed offsets, and OS/buffer-backed `tzdata` resolution). Pure calendar arithmetic, `UTC`, fixed offsets, `Instant`, and `Duration` require zero heap allocation and work freestanding; `Clock` is hosted-only or takes its time source as a passed-in value. Loading and querying IANA `tzdata` uses an explicit `Allocator` or caller-provided `tzdata` bytes — never a hidden global allocator — and reads host OS timezone definitions directly without `libc` (D-CMP-3).

### D-STD-9 — OS interface

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `os` provides `args()`, `env(name)`, `exit(code)`,
`getenv(name)`, process spawn, and signal handling as a later addition.
`os` is the only hosted package that assumes a platform; everything above it is
portable. Arguments and environment values are raw platform strings (OsString).
Conversion to `str` is explicit and returns an error on invalid UTF-8; lossy
conversion is a separately named function. Functions that return OS strings or
convert encodings take an allocator or caller buffer; none allocate implicitly.
Signal handling and process spawn are out of v0. `exit()` terminates immediately
and does not run pending defer blocks. Returning from `main` is the orderly path
and runs defer normally. Document that buffered output must be flushed before
`exit()`.

### D-STD-10 — Scope of v0.1

**Accepted (user-ratified 2026-12-21, amended).** `v0.1` ships a cohesive, C/`libc`-free (D-CMP-3) core standard library organized under short top-level package paths (D-STD-1, no `std.` root prefix): `builtin`, `mem` (with the `mem.heap` allocators; the `heap` package merged into `mem` on 2027-01-01 and `@import("heap")` is a hard error naming `mem.heap`), `collections`, `string`, `fmt`, `io`, `fs`, `math`, `os`, `time`, `thread`, `sync`, `backdrop`, `testing`, and `debug`. Closes Q-STD-2, Q-STD-3, and Q-STD-5.

**Amended 2026-12-21: see D-CON-15.**

**v0.1 package manifest:**

| Package | v0.1 scope and guarantees |
| --- | --- |
| `builtin` | Importable compile-time target/build constants (`builtin.os`, `builtin.arch`, `builtin.endian`, `builtin.ptr_bits`, `builtin.simd_bits`, `builtin.abi`, `builtin.optimize`, `builtin.compiler_version`, `builtin.target_name`, `builtin.os.is_unix()`) backed by Level-2 HIR dead-branch pruning and `<stem>_<os>_<arch>.va` / `<stem>_unix.va` file filtering; works identically in hosted and freestanding builds. |
| `mem` | Unified `Allocator` vtable (context plus `alloc`, `resize`, `remap`, `free`; raw fields behind `unsafe`) returning `T \| AllocError` where fallible (D-MEM-2, D-MEM-10, decision 0081). Typed alloc/create/destroy/dupe/grow/resize/remap/free, `zeroed`/`zero` for zero-valid types, checked alignment helpers, slice search, endian read/write, and safe byte reinterpretation for any-bit-pattern-valid, padding-free types. `copy` needs equal lengths and panics otherwise in every mode. The `mem.heap` namespace provides `fixed`, growing `arena`, `page`, `debug`, and general-purpose `gpa` allocators (D-MEM-7, decisions 0081/0083). Page stores its mapping base in a header, trims on Linux, releases at the exact base on Windows; GPA is size-class, locked, thread-safe; debug detects contract violations and leaks. |
| `collections` | Concrete `Bytes`, `String`, `IntList`, `IdList`, and `StrMap` with `in_frame()`, `on_buf()`, and `init(alloc)` storage modes, non-escaping views, and UTF-8-checked `bytes <-> str` conversions (D-STD-2, D-TYP-21). |
| `string` | UTF-8 validation, code-point iteration, ASCII case mapping, and substring search (D-STD-3). |
| `fmt` | Full formatting engine from day 1: `io.Writer` streaming (`write`/`writeln`), zero-alloc `buf_print`, frame-scoped `frame_print`, allocator-backed `alloc_print`, hosted stdio (`print`/`println`/`eprint`/`eprintln`), complete format specifier mini-language with compile-time validation, pure-VA float/int formatting, `Formattable`, and structural `{:?}`/`{:#?}` debug formatting. |
| `io` | Unified `io.Reader` and `io.Writer` vtable interfaces used across the entire stdlib and user ecosystem from day 1; in-memory adapters (`SliceReader`, `FixedWriter`, `Bytes`/`String` readers and writers), buffered wrappers (`BufReader`, `BufWriter`), runtime-retargetable `SwitchReader`/`SwitchWriter`, combinators (`MultiWriter`, `TeeReader`, `LimitReader`, `CountingReader`/`CountingWriter`), sinks and canonical sources (`io.sink()`, `io.empty()`, `io.zero()`), streaming copy helpers, and hosted stdio (`stdin`, `stdout`, `stderr`). |
| `fs` | Basic hosted file operations (`open`, `close`, `read_file`, `write_file`, read/write/seek) exposing `io.Reader`/`io.Writer` and backed directly by OS kernel APIs (D-CMP-3). |
| `math` | Checked/wrapping/saturating integer operations and core floating-point functions implemented in pure VA / LLVM intrinsics (no `libm`, per D-CMP-3). |
| `os` | Hosted `args()`, `env()`, and `exit()` (D-STD-9). Process spawning and signal handling deferred post-v0.1. |
| `time` | `Instant`, `Duration`, hosted `Clock` (D-STD-8), plus full civil date/time (`Date`, `Time`, `DateTime`, `ZonedDateTime`), proleptic Gregorian calendar arithmetic, ISO-8601/RFC-3339 parsing and formatting, and IANA timezone support (`Tzdb` / `Zone`, `UTC`, fixed offsets, and OS/buffer-backed `tzdata` resolution). |
| `thread` | OS threads (`spawn`, `join`), lexically bounded `thread.scope` (D-CON-8), `Channel`. No thread pool (D-CON-12). |
| `sync` | `Mutex`, `RwLock`, `Condvar`, and atomic primitives (D-CON-3, D-CON-4, D-CON-5, D-STD-1). |
| `backdrop` | Cancellation and deadlines via `Backdrop` views, `OwnedBackdrop`, `CancelSource`, and `BackdropError`; replaces `CancelToken` (D-CON-15). `with_cancel(alloc)` is the only constructor and returns `[OwnedBackdrop, CancelSource] \| mem.AllocError`. |
| `testing` | Failing allocator for OOM fault injection exists today (`testing.failing`, decision 0083). Full framework (`test`/`bench` blocks, task and leak isolation, rich diff assertions, `expect_panic`, exhaustive `check_oom`, seeded PRNG/property helpers, lifecycle hooks, and `tmp_dir`) is designed, not built. |
| `debug` | Stack-trace capture and panic diagnostic formatting (D-ERR-4). |

**Compile-time target introspection, Level-2 HIR pruning, and file-level filtering (`builtin`, D-CMP-3, Q-STD-2, Q-STD-3):**

- **Importable `builtin` target enums and constants:** `@import("builtin")` exposes `builtin.os` (`enum Os { linux, macos, windows, freebsd, wasi, freestanding }`, plus `builtin.os.is_unix()`, true only for linux, macos, and freebsd), `builtin.arch` (`enum Arch { x86_64, aarch64, riscv64, x86, arm, wasm32 }`), `builtin.abi` (`enum Abi { gnu, musl, msvc, none }`), `builtin.endian` (`enum Endian { little, big }`), `builtin.ptr_bits` (`u8`: `32` or `64`), `builtin.simd_bits` (`u16`: widest native vector register in bits for the target as configured, `128` on x86_64/aarch64 and `0` where vectors scalarize), `builtin.optimize` (`enum Optimize { debug, release_safe, release_fast, release_small }`), `builtin.compiler_version` (`str`), and `builtin.target_name` (`str`, the canonical `<arch>-<os>-<abi>` name). The enums are closed, the facts are per compilation and not user-settable, and runtime reads materialize as constants. There is no `builtin.mode`; the `--mode` flag keeps its name. Because `builtin` has no OS runtime dependencies, it is available in both hosted and `--freestanding` builds. See decision 0079.
- **Level-2 HIR constant folding and untaken-branch pruning:** Any `if` or `switch` whose condition evaluates to a compile-time `builtin` target/build constant is resolved in **HIR** prior to name resolution and typechecking of branch bodies. All branches are syntax-parsed (preventing dead-branch syntax rot), while **only the taken branch is name-resolved, typechecked, and lowered to MIR/LLVM**. Untaken branches may reference OS- or ISA-specific symbols without causing unresolved-symbol errors on other targets, and zero branch instructions ever reach MIR or LLVM in any build mode. A branch may skip typechecking only when the target facts alone prove it dead; any non-target part of a mixed condition is treated as unknown (decision 0079, D3; the general three-valued form is M2, and until then mixed conditions are checked).
- **File-level target filtering:** Package file discovery filters source files matching `<stem>_<os>.va`, `<stem>_<arch>.va`, `<stem>_<os>_<arch>.va` (canonical `os`-then-`arch` suffix order), and `<stem>_unix.va` / `<stem>_unix_<arch>.va` (where `_unix` matches `.linux`, `.macos`, and `.freebsd`). Files whose platform/architecture suffix does not match the active target are excluded before compilation.

**Unified `io.Reader` / `io.Writer` and sink architecture (`io`, integrating D-TYP-21, D-MEM-14, D-MEM-10, and Q-STD-3):**

- **Concrete vtable interfaces (no v0 generics required):** `io.Reader` (`read(buf: []u8): usize | IoError`, where `0` signals EOF) and `io.Writer` (`write(data: []const u8): usize | IoError`, plus `flush(): void | IoError`) are uniform fat-pointer/vtable values (matching `mem.Allocator` in D-MEM-2). Every byte-oriented API across `io`, `fs`, `collections`, `fmt`, and user libraries accepts or exposes `io.Reader` / `io.Writer` directly.
- **Seamless source/destination switching and sinks:** Because `io.Reader` and `io.Writer` share a single concrete runtime representation, callers can swap sources or destinations dynamically (`stdout`, `fs.File`, `collections.Bytes`, `FixedWriter`, future network streams, or `io.sink()`), retarget live streams via `io.SwitchReader` / `io.SwitchWriter`, fan out writes via `io.MultiWriter`, or mirror reads via `io.TeeReader`. `io.sink()` provides a first-class discarding `io.Writer` sink; `io.empty()` and `io.zero()` provide canonical `io.Reader` sources.
- **Zero-hidden-allocation streaming (D-MEM-14):** `io.copy_buf(dst: io.Writer, src: io.Reader, scratch: []u8)` and `io.copy_in_frame(dst, src)` stream data using caller-provided or lexical-frame scratch buffers without touching a heap allocator. Convenience helpers `read_all`, `read_exact`, and `write_all` work uniformly over any `io.Reader` / `io.Writer`.
- **Freestanding vs. hosted split (Q-STD-3):** All `io` interfaces, memory/slice adapters, buffered wrappers, combinators, sinks, and copy helpers are OS-independent and available in freestanding builds; only `io.stdin`, `io.stdout`, and `io.stderr` are hosted-only.

**Full `fmt` engine from day 1 (`fmt`, integrating D-CMP-3, D-MEM-14, D-MEM-7, and D-TYP-21):**

- **Zero-hidden-allocation output targets:**
  - `fmt.write(writer: io.Writer, template, ...)` / `fmt.writeln(...): void | IoError`: stream directly to any `io.Writer` (files, `collections.Bytes`, `collections.String`, `io.sink()`, custom writers) with zero intermediate heap allocation.
  - `fmt.buf_print(buf: []u8, template, ...): str | AllocError`: format into a caller-provided slice (D-MEM-14) with zero OS or heap calls, returning `AllocError.OutOfMemory` if `buf` is too small.
  - `fmt.frame_print(template, ...): str`: allocate the formatted string inside the active lexical/call-frame bump-arena (D-MEM-14), reclaimed in $O(1)$ on frame exit and statically prevented from escaping the frame.
  - `fmt.alloc_print(alloc, template, ...): collections.String | AllocError`: format into an explicit `mem.Allocator`-backed `collections.String` (D-MEM-7, D-MEM-10).
  - `fmt.print(...)`, `fmt.println(...)`, `fmt.eprint(...)`, and `fmt.eprintln(...)`: hosted convenience wrappers writing to `io.stdout` / `io.stderr`.
- **Complete format specifier mini-language (compile-time checked):** Supports positional placeholders (`{}`, `{0}`, `{1}`), named placeholders (`{name}`), literal brace escaping (`{{`, `}}`), fill and alignment (`<`, `>`, `^`, sign-aware numeric zero-padding `=`), explicit signs (`+`, `-`, space), alternate forms (`#` for `0x`/`0b`/`0o` prefixes and multi-line `{:#?}` pretty-printing), static and dynamic width/precision (`{:*>` / `{:.*}`), and representation types (`d`, `x`/`X`, `o`, `b`, `p`, `c`, `s`, `q` escaped strings/bytes, `e`/`E`, `f`/`F`, shortest round-trip `g`, and `?` structural debug). Compile-time format strings are validated in HIR/MIR for placeholder arity, index bounds, and type compatibility with format specifiers.
- **Pure-VA numeric and float formatting (D-CMP-3):** All integer formatting and IEEE-754 floating-point formatting (`f16`/`f32`/`f64`, including shortest round-trip Ryū/Dragonbox-class formatting plus fixed and scientific notation) are implemented in pure VA with zero `libc`/`snprintf` dependency.
- **Custom and structural formatting without v0 generics (D-TYP-21):** User types implement custom formatting via the `fmt.Formattable` convention (`fn format(self, w: io.Writer, spec: fmt.Spec): void | IoError`), while structs, enums, tagged unions, error unions (`T | E`), optionals (`?T`), and slices receive compiler-derived `{:?}` / `{:#?}` structural formatting lowered through type-erased `fmt.Arg` descriptors.

**Time, date, calendar, and timezone architecture (`time`, reconciling D-STD-8):**

- Pure calendar arithmetic, `UTC`, fixed UTC offsets, `Instant`, and `Duration` require zero heap allocation and work in both hosted and freestanding builds.
- Loading and querying IANA `tzdata` rules uses an explicit `Allocator` (D-MEM-7 / D-MEM-14) or caller-provided `tzdata` bytes — never a hidden global allocator — and reads host OS timezone definitions directly without `libc` (D-CMP-3).

**First-class `testing` framework (`testing`, integrating D-ERR-13, D-MEM-7, and D-MEM-10):**

- **Discovery, tags, and runner:** `test "name" { ... }` declarations discovered via VA's standard package mechanism (Q-STD-2), supporting CLI substring filtering (`--filter`), `#[tag("...")]` selection/exclusion, `testing.skip("reason")`, and human, JSON, and TAP output formats.
- **Per-test task and memory isolation:** Each test executes in its own isolated task and lexical frame region (D-MEM-14) with a leak- and poison-checked `testing.allocator` (`mem.heap.debug` + D-MEM-13). A panicking test unwinds only to its test task boundary (D-ERR-13) and records a failure with a backtrace without aborting remaining tests; any unfreed `testing.allocator` block at test exit fails the test with allocation traces.
- **Rich assertions and diffs:** `expect`, `expect_eq`, `expect_ne`, ordering matchers (`expect_lt`, `expect_le`, `expect_gt`, `expect_ge`), floating-point `expect_approx_eq`, and `expect_str_eq` / `expect_bytes_eq` with byte/line diff formatting on mismatch (polymorphic across primitive, slice, and structural types without user-space v0 generics).
- **Error-union and panic matchers:** `expect_ok(expr)` (unwraps `T | E` or fails with formatted error), `expect_err(expr, ErrorTag)`, and `expect_panic(fn() ...)` / `expect_panic_msg(fn() ..., "sub")` (spawns an isolated child task and asserts that `join()` observes the D-ERR-13 panic tag).
- **Deterministic OOM fault injection:** `testing.FailingAllocator` (returns `AllocError.OutOfMemory` on the $N$-th allocation) and `testing.check_oom(fn(alloc) ...)` (exhaustively runs $N = 0, 1, 2, \dots$ until completion) to verify `T | AllocError` (D-MEM-10) cleanup and `defer` paths.
- **Seeded PRNG and property helpers:** Built-in deterministic `testing.Rng` controlled by `--seed <u64>` (automatically printed on failure), offering `int_range`, `bytes`, `shuffle`, and `testing.for_all(iterations, fn(rng) ...)`.
- **Suite lifecycle and temp fixtures:** `before_all`, `after_all`, `before_each`, and `after_each` hooks, plus `testing.tmp_dir()` for isolated per-test scratch directories automatically deleted at teardown.
- **Micro-benchmarking (`bench`):** `bench "name" { ... }` blocks (and `testing.Bench`) measuring warmup, iteration counts, `ns/op`, and heap allocation count/bytes via `time.Instant` and `testing.allocator` counters.

**Standard package mechanism (closes Q-STD-2):** Standard library packages use VA's ordinary package/module resolution system (D-STD-1, D-MOD-*) loaded from a built-in toolchain package root, rather than compiler magic. Only compiler-provided `builtin` target constants, low-level compiler intrinsics, and raw syscall primitives use compiler-intrinsic backing.

**Freestanding / `no_std` builds (closes Q-STD-3):** Because VA has no monolithic `std` root (D-STD-1) and no hidden global runtime/allocator, freestanding targets simply import OS-independent packages (`builtin`, `mem`, `mem.heap.fixed`, `mem.heap.arena`, `collections`, `string`, `math`, `io` interfaces/adapters/sinks, `fmt` writer/buffer/frame/allocator formatting, and pure `time` calendar/UTC/buffer-TZ APIs) and omit hosted packages. Compiling with a freestanding target disables hosted `_start` `args`/`env` initialization, switches panics to immediate termination (D-ERR-4), and rejects imports of hosted-only packages/symbols (`os`, `fs`, `io.stdin`/`stdout`/`stderr`, `fmt` stdio helpers, `thread`, `time.Clock`, `mem.heap.page`) at compile time. Cancellation is supported via `backdrop.root()`, `child()`, and `with_cancel(alloc)` (the node storage comes from the caller's allocator and is quarantined there until teardown; only the final `OwnedBackdrop` close cancels); `with_deadline` and `with_timeout` require a hosted monotonic clock (`time.Clock`, `D-STD-8` / `Q-STD-3`) and are unavailable in freestanding builds.

**Portable interfaces vs. raw syscalls (closes Q-STD-5):** Public packages (`fs`, `os`, `io`, `time`, `thread`, `sync`, `mem.heap.page`) expose portable, safe VA interfaces. Platform-specific raw syscalls and kernel bindings (D-CMP-3: Linux syscalls, macOS `libSystem`, Windows `ntdll`/`kernel32`) reside in a platform-gated low-level `sys` package behind `unsafe` boundaries (D-SAF-12), organized via `builtin` HIR pruning and `_<os>_<arch>.va` / `_unix.va` files.

**Explicitly deferred post-v0.1:** Generics (`Vec(T)`, `HashMap(K, V)`, `Deque(T)`), thread pools (D-CON-12), process spawning and OS signals (D-STD-9), networking (`net`), and full Unicode normalization/grapheme segmentation.

**Why.** Reconciles D-STD-10 with all accepted stdlib, memory, concurrency, and `libc`-free backend decisions; provides `#ifdef`-free cross-platform compilation (`builtin` + Level-2 HIR pruning + `_<os>_<arch>.va` / `_unix.va` file filtering), universal `io.Reader`/`io.Writer`/sinks, full `fmt`, full date/calendar/timezone support (`time`), and a battery-included `testing`/`bench` suite from day 1 without generics or hidden global state; and cleanly settles package resolution, freestanding builds, and the `sys` syscall boundary.

**Costs.** Implementing HIR constant-folded branch pruning, suffix-filtered file discovery, the unified `io` combinator/adapter suite, full pure-VA float/format specifier engine, proleptic Gregorian calendar math, `tzdata` parsing, and built-in test/benchmark runner in C/`libc`-free VA adds upfront stdlib and compiler implementation work for `v0.1`.

**Closures and reconciliations.** Closes Q-STD-2, Q-STD-3, and Q-STD-5. Reconciles D-STD-1 (adding `builtin` and short package paths), D-STD-2, D-STD-3, D-STD-8 (expanded to full date/calendar/timezone support), D-STD-9, D-MEM-2, D-MEM-7, D-MEM-10, D-MEM-13, D-MEM-14, D-CON-3/4/5/8/12, D-ERR-4, D-ERR-5, D-ERR-13, D-SAF-11, D-SAF-12, and D-CMP-3.

## Open questions

- **Q-STD-1** (Closed 2026-12-20 by D-ECO-5, D-ECO-6) std ships with the toolchain and follows the 1.x additive / edition-gated compatibility policy.
  independently? Independent versioning allows fixes without a language
  release but complicates compatibility promises.
- **Q-STD-2** (Closed 2026-12-21 by D-STD-10) Does the standard library use the same package mechanism as user code, or is it special-cased in the compiler? Standard packages use ordinary package/module resolution loaded from a built-in toolchain package root, not compiler magic; only `builtin` target constants, compiler intrinsics, and raw syscall primitives use compiler-intrinsic backing.
- **Q-STD-3** (Closed 2026-12-21 by D-STD-10) Are there `no_std` builds where `std` is absent entirely? Yes — freestanding builds import only OS-independent packages and omit hosted packages; hosted-only imports (`os`, `fs`, `io.stdin`/`stdout`/`stderr`, `fmt` stdio helpers, `thread`, `time.Clock`, `mem.heap.page`) are rejected at compile time.
- **Q-STD-4** (Closed 2026-12-20 by D-ECO-7) Deprecated items remain for at least one minor release (or until the next edition post-1.0) with a warning naming the replacement or rationale.
  deprecate for one minor release, remove in the next major.)
- **Q-STD-5** (Closed 2026-12-21 by D-STD-10) Does the library expose raw syscalls, or only portable interfaces? Public packages expose portable, safe VA interfaces; platform-specific raw syscalls and kernel bindings live in a platform-gated low-level `sys` package behind `unsafe` boundaries.

## Cross-references

- Allocator interface: [07 Memory](07-memory.md).
- Format string checking: [13 Metaprogramming](13-metaprogramming.md).
- Test framework: [14 Tooling](14-tooling.md).
- Platform assumptions: [11 Systems access](11-systems-access.md).
