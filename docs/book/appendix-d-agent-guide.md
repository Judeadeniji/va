# Appendix D: Agent guide

Dense rules for coding agents writing VA. If you remember nothing else,
remember the table. Fragments below are not complete programs; the canonical
program is complete and verified. When unsure, write the smallest version,
run `va check`, and read the diagnostic: it states the fix in plain language
(chapter 15). Never invent syntax or library APIs to fill a gap.

## Do and do not

| Do | Do not |
| --- | --- |
| `const x = 42` immutable | `x = 42` to declare (reassignment only) |
| `var x = 42` mutable | `let x = 42`, `val x = 42` (neither exists) |
| `comptime const N = 42` compile-time | plain `const` where a compile-time value is required |
| `_ = f()` discard | `const _ = f()` (rejected) |
| explicit `return expr` in functions | last expression as implicit return |
| `fn add(a: i32, b: i32): i32` colon return type | `fn add(a: i32, b: i32) -> i32` |
| `return` or `return void` in `void \| E` | returning an error union by accident |
| `fmt.println("hi {}", [42])?` | `try`/`catch`, `.unwrap()`, exceptions |
| `enum(error) E { Bad }` | `error enum`, `!T` spelling |
| `?T`, `null`, `if (v) \|value\| { ... }` | nullable pointers, `nil`, `NULL` |
| `const fmt = @import("fmt")` | `import fmt`, `std.fmt`, `@import("std/fmt")` |
| `va dump --llvm prog.va` | `--emit-llvm-ir` or any `--emit-*` flag (removed) |
| newline-terminated statements | semicolons |
| `#[attr]` attributes, `@intrinsic` | `@attr`, `#[intrinsic]` |
| handle or `?` every error union | silently dropping errors |
| join or detach every `JoinHandle` | `_ = thread.spawn(...)` |
| explicit allocator, `fn[alloc]` | assuming a global allocator |
| `unsafe { ... }` for raw pointers | dereferencing outside `unsafe` |
| `va check prog.va` to verify | assuming code compiles because it looks right |

## Canonical program

```va
const fmt = @import("fmt")
const io = @import("io")

fn main(): void | io.IoError {
    fmt.println("hello {}", [42])?
    return
}
```

Both imports are needed: `fmt` for printing, `io` for the `io.IoError` in
the return type. `fmt.println` takes a template string and an argument list
in brackets. `{name}` inside the template interpolates a local directly:

```va-fragment
const name = "va"
fmt.println("hello {name}", [])?
fmt.println("value {}", [42])?
```

## Bindings

- Three forms only: `const` (runtime immutable), `var` (mutable),
  `comptime const` (compile-time constant). Every declaration carries its
  keyword.
- `const` and `comptime const` require an initializer. `var x: i32` without
  one is zero-initialized; the annotation is required in that form.
- Bare `x = expr` reassigns an existing `var` and never declares. Assigning
  to an undeclared name or a `const` is E0307, and the message tells you
  which form to write.
- `_ = expr` evaluates and discards. Must-consume values (join handles,
  cancel sources) cannot be discarded even this way.
- No implicit numeric conversion. `i32` is not `i64`, `1` is an integer and
  `1.0` is a float, and there are no literal suffixes like `10u32`. Convert
  with `T(x)`, `@int_cast(x)` (checked, panics), or `@truncate(x)` (wraps).

## Functions and control flow

- Return type follows a colon: `fn add(a: i32, b: i32): i32`. It may be
  omitted and inferred, but write it for public functions.
- Returns are explicit. A function body's last expression is never returned.
  Every path through a value-returning function must `return`, or E0314.
- `if` and `switch` are expressions: each arm's last expression is its
  value. `const label = if c { 42 } else { 0 }` and
  `return switch c { case Color.Red { 1 } ... }` need no `return` inside
  arms. This implicit value belongs to control flow, not to functions.
- `switch` is exhaustive, has no fallthrough, and a missing case is E0316
  naming the case. Add the case or an `else` arm.
- Loops: `for x in xs`, `for i in 0..n` (exclusive), `for i in 0..=n`
  (inclusive), `while cond`, `while true` with `break`. There is no `loop`.
- `defer { ... }` runs at scope exit on every path. `errdefer { ... }` runs
  only on error return. `return` inside either is an error.
- Statements end at newlines. A line continues when syntactically
  incomplete: inside unclosed brackets, or ending with an operator, comma,
  colon, `=`, or member-access dot.

## Structs, enums, methods, visibility

- Struct fields are private by default. `pub` is per field:
  `struct Point { pub x: i32, pub y: i32, cache: i32 }`. There is no
  blanket `pub struct` field export; mark each field.
- Construction names every field: `Point { x: 40, y: 2, cache: 0 }`.
- Enum payload variants have named fields in parentheses:
  `enum Shape { Circle(radius: i32), Rect(w: i32, h: i32) }`. Construct with
  named fields, `Shape.Circle(radius: 6)`. Match with payload bindings:
  `case Shape.Circle => |radius| { ... }`,
  `case Shape.Rect => |w, h| { ... }`. Not `Circle { radius: i32 }` in the
  declaration and not `Shape.Circle { radius: 6 }` at construction.
- Tag-only enums: `enum Color { Red, Green, Blue }`, matched as
  `case Color.Red { 1 }`. No `.Red` shorthand. Enum values do not convert
  to integers implicitly.
- Methods are free functions with `self` first:
  `fn sum(self: *Point): i32`, called as `p.sum()`. No `impl` blocks, no
  classes, no inheritance. Imported methods, ordinary and generic, keep
  dot syntax across modules when marked `pub`; the qualified form
  `account.funds(&a)` also works.
- `pub` exports an item from its module; `pub(package)` limits it to the
  package. Types and values are separate namespaces.

## Type functions

- Generics are type functions. A parameter of type `type` is the generic
  parameter: `fn max(T: type, a: T, b: T): T`, called `max(i32, 40, 2)`.
- No `comptime` keyword on a type parameter. No angle brackets anywhere:
  `List<i32>` is a comparison, not a type.
- A function returning `type` builds a type:
  `fn List(T: type): type { return struct { items: []T, len: usize } }`,
  then `const IntList = List(i32)`.
- Type functions cross modules. A `pub` generic instantiates through its
  import binding: `helper.max(i32, ...)`, `helper.List(i32)`, re-exported
  generics, and generic methods with dot syntax (`xs.total()`). The same
  instantiation is the same type however it is reached, including diamond
  imports. Private templates stay private, but a public template body may
  use its own module's private helpers.
- Built-in parameterized forms are the exception and always work: `?T`,
  `[]T`, `[N]T`, `T | E`, `thread.JoinHandle(T)`.

## Unions, errors, optionals

- General unions narrow by member type in `switch`:
  `case i32 { return x }` keeps the scrutinee name, narrowed;
  `case str => |s| { return 7 }` binds the payload under a new name. Named
  member types take the arrow form: `case Point => |p|`.
- `if x is i32 { ... }` narrows `x` to `i32` in the then branch and to the
  remaining members in the else branch. Assigning to a narrowed name ends
  the narrowing.
- Error sets are `enum(error) E { Bad }`. Fallible functions return
  `T | E`. Test with `@is_error(v)`, which narrows; propagate with postfix
  `?` when your function's error type can carry the callee's error.
- Optionals are `?T` with `null` for absence. Pointers are never null; use
  `?*T`. Unwrap with the if-binding `if (v) |value| { ... }`.
- Status note: the fallback form `v || fallback` is currently broken when
  `v` is `null`: it panics with `unwrap of null optional` instead of
  yielding the fallback. It works when `v` is present. Use the if-binding
  until this is fixed. `v.?` asserts presence and panics if absent; prefer
  the if-binding.

## Concurrency

- `thread.spawn(work)` returns a `thread.JoinHandle(T)`. It is must-consume:
  `join()` or `detach()` exactly once on every path, or E0501. `join()`
  returns the value or a panic error; handle it like any error union with
  `@is_error`.
- `thread.spawn(work, [42])` delivers the argument tuple to the
  child by copy or move under the capture rules below.
- Cancellation is explicit: blocking functions take a `backdrop.Backdrop` as
  their first parameter. There is no global cancellation state and no
  ambient context to look up.
- `backdrop.with_cancel(alloc)` returns
  `[backdrop.OwnedBackdrop, backdrop.CancelSource] | mem.AllocError`.
  Both handles are must-consume like a join handle: `close()` each
  exactly once, typically deferring both closes right after
  creation. Derive views with `owned.backdrop()`; `owned.clone()`
  adds a reference and only the final owned close cancels, while
  `src.cancel()` and `src.close()` cancel immediately. The source
  and the view have no `clone()`. Node storage is quarantined in
  `alloc` until allocator teardown, so the allocator must outlive
  every handle, view, and watcher in every thread; moving a handle
  does not extend the allocator's lifetime, and unsafe teardown
  while any is live is undefined behavior at the unsafe site. The
  no-UB promise for safe code is not met yet. Forgetting a close
  is a compile error, not a leak.
- Both backdrop handles are `#[synchronized]` standard library
  types, compiler-validated over their complete safe interface,
  and move across unscoped spawn, scope, and channels in safe
  code. Capture consumes them; clone the owned handle first to
  keep one. The `Backdrop` view is frame-bound: unscoped capture
  and channel payloads containing a view are rejected. A user
  type cannot claim `#[synchronized]` in this version.
- Values cross threads by copy or move. A type containing a mutable
  pointer or slice cannot be passed to `spawn` in safe code,
  unless it is a synchronized type above.

## Imports and the standard library

- Imports are values: `const fmt = @import("fmt")`. There is no `import`
  keyword. Standard library packages use short paths (`"fmt"`, `"io"`,
  `"thread"`, `"backdrop"`); there is no `std.` prefix. Local files import
  by relative path: `@import("./helper")`. Only `pub` items cross modules.
- The freestanding standard library core is real VA source under
  `stdlib/`: `mem`, `heap`, `io`, `fmt` helpers, `collections`
  (`List(T)` and `Map(K, V)` type functions), `math`, `time`, `string`,
  and `testing` (failing allocator). Chapter 11 is the tour. Patterns that work:
  `var fixed = heap.fixed(storage[0..N])`, `var alloc =
  fixed.allocator()`, `var xs: collections.List(i32) =
  collections.List(i32).init(alloc)`, `xs.push(v)?`, `unsafe { xs.deinit() }`;
  `collections.List(T).on_buf(buf)` and
  `collections.Map(str, V).str_on_buf(entries)` for caller-provided storage;
  `io.fixed_writer`/`io.slice_reader` with `fmt.write_str(bd, &w, s)`/`write_i64`
  and `w.write_all(bd, data)`/`r.read_exact(bd, buf)`/`dst.copy_from(bd, src, scratch)`.
  Stream errors are `io.IoError | backdrop.BackdropError`; `fmt.write(bd, writer, ...)`
  is cancellable, `fmt.println` is not.
- Annotate list and map bindings with the full type
  (`collections.List(i32)`, `collections.Map(str, i32)`). Unannotated,
  method calls do not resolve in the current compiler. Annotate
  `collections.Bytes.init(alloc)` results as `collections.List(u8)`.
- Allocators: `heap.fixed` over your buffer, `heap.arena` growing over a
  backing allocator, `heap.page()` for OS pages, `heap.gpa()` the locked
  thread-safe general-purpose allocator, `heap.debug(backing)` for
  contract detection, and `testing.failing(backing, n)` for OOM
  injection. No global allocator. `fixed`/`arena`/`failing` are
  single-threaded; `page`/`gpa` are thread-safe; freestanding builds
  reject `page`/`page_size`/`gpa`. Allocation failure is `mem.AllocError`. Use the typed `mem`
  helpers (`alloc_slice`, `resize_slice`, `remap_slice`, `grow_slice`,
  `create`, `destroy`, `dupe`, `free_slice`), always passing the
  allocator by value; raw allocator construction and dispatch
  (`allocator_from_raw`, `allocator_raw_alloc` and siblings), raw byte
  helpers other than `alloc_bytes`, uninitialized forms, and
  forged view constructors require `unsafe`. `resize_slice` and
  `remap_slice` return `?[]T`; after success the old slice is dead, after
  failure it is still valid. `mem.copy` needs equal lengths and panics
  otherwise in every mode. Resetting a fixed buffer or arena invalidates
  everything allocated from it.
- Status notes: `collections.Map(i64, V).int_on_buf(entries)` fails
  to link, use `Map(K, V).on_buf`/`Map(K, V).init` with hash and eq
  closures. `fmt.buf_print`
  is not implemented, use `fmt.format_*` and `fmt.write_*` building
  blocks. `io.stdout()` is a real `Writer` value for `write_all(bd, ...)`
  and a `fmt.write(bd, ...)` target. Hosted packages such
  as `net` are not written yet; `sync` has atomics only, and
  `thread.spawn`/`thread.scope` are compiler forms. Do not invent package APIs: if you
  have not seen it in this book, in `stdlib/<pkg>/src/lib.va`, or
  verified it with `va check`, it probably does not exist. An unknown
  import is one clear diagnostic (E0202), and an unknown member is
  E0203; believe them and stop, do not guess a second spelling.

## Tooling facts

- `va` alone prints grouped help (or builds the package entry inside a
  package). `va help <cmd>` is per-command help and the authority.
- Verify with `va check prog.va` before claiming code works. `va run
  prog.va` compiles and runs. `va test` and `va bench` run the blocks in
  the source; filter with `--filter TEXT`.
- `va dump` is the one dump mechanism: `va dump prog.va` for MIR,
  `va dump --llvm prog.va`, `va dump --asm prog.va`, `-o FILE` to write a
  file. `va dump --builtin` prints the builtin target facts for the
  selected `--target` and `--mode` and needs no entry file. There are
  no `--emit-*` flags; using one is an error pointing at the `va dump`
  equivalent for the common spellings.
- Builtin facts are `builtin.os` (including `wasi`), `builtin.arch`,
  `builtin.abi` (gnu, musl, msvc, or none), `builtin.endian`,
  `builtin.ptr_bits`, `builtin.simd_bits`, `builtin.optimize`,
  `builtin.compiler_version`,
  and `builtin.target_name`. There is no `builtin.mode` or
  `builtin.BuildMode`; the `--mode` flag keeps its name. Targets are
  `ARCH-OS[-ABI]`; the default ABI is `none` except on Windows
  (`none` everywhere, `msvc` is the explicit CRT opt-in), and VA
  links no libc by default.
- Binary naming: `prog.va` builds `prog` (`prog.exe` on Windows,
  `prog.wasm` for wasm), never `a.out`. `-o NAME` overrides. Package builds
  use the package name.
- Exit codes: 0 success, 1 compile or test failure, 2 usage error, 101
  panic. `va run` forwards the program's own exit code.
- `va fmt FILE` formats in place (4-space indent, canonical, no config).
  Run it on files you write. `va explain E0307` explains any diagnostic
  code offline.
- Global options go before or after the command:
  `va --color=off check prog.va` equals `va check --color off prog.va`.
  `--message-format=json` gives machine-readable diagnostics with exact
  spans; parse that instead of scraping human output.

## Attributes versus intrinsics

- Attributes: `#[deprecated("use new_fn instead")]`, `#[allow(unused)]`,
  `#[align(16)]`, `#[packed]`, `#[c]`, `#[tag("slow")]`. They attach to
  declarations. An unknown attribute, or one on the wrong declaration kind,
  is an error.
- Intrinsics: `@import`, `@size_of`, `@int_cast`, `@is_error`, and the rest
  of the closed list in appendix B. An unknown `@name` is E0318. Do not
  invent intrinsics.
- `unsafe { ... }` gates raw pointer dereference, `extern` calls, and
  unchecked intrinsics such as `@ptr_cast` and `@unchecked_index`. Keep the
  block as small as possible. Forgetting it is E0400 naming the operation.

## Working method

1. Write the smallest complete program that shows the behavior.
2. `va check` it. Read the first diagnostic; it names the fix. Fix that one
   before reading further output.
3. `va run` it and confirm the exit code or output you expected. A program
   returning 42 is a fine test oracle.
4. `va fmt` the file. Add a `test "name" { ... }` block when the behavior
   should stay true, and run `va test`.
5. If a diagnostic contradicts this guide, trust the compiler, note the
   disagreement, and do not code around it silently.
