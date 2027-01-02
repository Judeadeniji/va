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
| `share()` a `sync` handle, `deinit()` or `close()` each exactly once | copying a handle to share it, or `close()` then `deinit()` |
| pass allocators by value, call methods on the receiver | `&alloc` where `mem.Allocator` is expected, reaching into private fields |
| `vec(i32, 4) { 1, 2, 3, 4 }`, `@splat`, `@vec_load`/`@vec_store`, `@shuffle`/`@select`, `@reduce_add` pairwise tree, `builtin.simd_bits` to branch on hardware width | `v + 1` broadcast, raw vector pointer access in safe code, assuming the lane count is the hardware register width, expecting left-to-right reduction |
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

```va
const fmt = @import("fmt")
const io = @import("io")

fn main(): void | io.IoError {
    const name = "va"
    fmt.println("hello {name}", [])?
    fmt.println("value {}", [42])?
    return
}
```

That program prints `hello va` and `value 42`. Nothing is imported
implicitly: a fragment or program that names `fmt`, `io.IoError`, or
any other package member needs that package's `@import` in the same
file, and a fragment showing imports or a `main` should be copyable
apart from companion files the prose names.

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
  only on error return. `return` inside either is an error. Capture: a
  variable only read in the deferred block is copied at registration; a
  variable assigned or written through in the block (field or index
  assignment, address taken, pointer-receiver method such as
  `xs.deinit()`) resolves at exit against the binding's current state, so
  deferring a container `deinit()` right after creation frees its grown
  state. A plain read of a slice variable snapshots its header, so do not
  defer `free_slice(xs)` and then grow and reassign `xs`.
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
- Methods are owner-qualified with `self` first:
  `fn Point.sum(self: *Point): i32`, called as `p.sum()`. Generic owners
  declare binders in the head, `fn List(T: type).get(self: *List(T)): T`;
  never retype the binder in the parameter list, and never pass type
  arguments at a method call site, they are inferred. A concrete head,
  `fn List(u8).get(...)`, specializes one instantiation and must keep the
  exact generic signature. No `impl` blocks, no classes, no inheritance.
  Imported methods, ordinary and generic, keep dot syntax across modules
  when marked `pub`. A pointer receiver needs a `var` place, not a `const`
  binding or a temporary.
- `pub` exports an item from its module; a package exports only what
  its entry re-exports. Unmarked declarations and methods stay in
  their defining module, unmarked fields in their defining package. Types and values are separate namespaces.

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
- Types compare at compile time: `T == i32`, `T != str`,
  `@type_eq(A, B)`, and `switch T { case i32 { ... } else { ... } }`.
  `@type_eq(value, T)` reflects: whether the type of value is `T`,
  without evaluating value.
  Identity is nominal and aliases expand. An `if` decided by a type
  comparison, a `comptime if` with a known condition, and a type
  switch only typecheck the taken side, so branches may use
  operations that only make sense for their type. A type switch
  requires `else`, and takes no guard or payload.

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
- `sync` is a full package, not atomics only. Atomics
  (`sync.AtomicI64` and siblings, `sync.fence`) take an explicit
  `sync.Ordering` written at the call site. The blocking primitives
  are `Mutex(T)`, `RwLock(T)`, `Frozen(T)`, bounded `Channel(T)`,
  `UnboundedChannel(T)`, `BytesChannel`, `Once`, `OnceValue(T)`,
  `Semaphore`, `WaitGroup`, and `Condvar`. Construct them method-first
  (`sync.Mutex(i64).init_page(41)?`, `sync.Channel(i32).init_page(2)?`)
  or through an explicit `mem.ThreadSafeAllocator` with `init`.
  Handles are must-consume: copying moves, `share()` is the only way
  to get another handle, and `deinit()` or `close()` finishes one
  exactly once on every path, so defer the finish right after
  creation. `close()` then `deinit()` on the same handle is a
  compile error, not cleanup. Blocking operations take the backdrop
  first (`counter.get(bd)?`, `tx.send(bd, value)`, `rx.recv(bd)?`);
  the `try_*` forms never block. `Mutex.with(bd, f)` hands the
  callback a `*T` place that cannot escape it. A must-consume
  payload or channel element, container values such as
  `collections.List(T)` included, is admitted and finished at
  teardown; copy-out operations on it are rejected, and the
  payload place is borrowed through `with` or `write`. The blocking primitives run on Linux; on other
  targets the wait path is unverified, and `thread.spawn` and
  `thread.scope` are compile errors naming the target off Linux.
  Joining is not cancellable yet: there is no `join(bd)` form.

## Imports and the standard library

- Imports are values: `const fmt = @import("fmt")`. There is no `import`
  keyword. Standard library packages use short paths (`"fmt"`, `"io"`,
  `"thread"`, `"backdrop"`); there is no `std.` prefix. Local files import
  by relative path: `@import("./helper")`. Only `pub` items cross modules.
- The standard library is fourteen real packages of VA source, each
  with its own `va.toml` and `lib.va` entry under `stdlib/`: `mem`,
  `collections`, `sync`, `backdrop`, `io`, `fmt`, `fs`,
  `math`, `os`, `process`, `string`, `testing`, `thread`, and `time`.
  There is no `net` or `debug` package, and `testing` is only the
  failing allocator. Chapter 11 is the tour, chapter 12 the
  concurrency packages. Fields are private by default across the
  library: use the method surface (`len()`, `view()`, `written()`,
  `share()`, `deinit()`) and never construct a library type by naming
  its fields or read storage behind a method's back. Patterns that work:
  `var fixed = mem.heap.fixed(storage[0..N])`, `var alloc =
  fixed.allocator()`, `var xs: collections.List(i32) =
  collections.List(i32).init(alloc)`, `xs.push(v)?`, `unsafe { xs.deinit() }`;
  `collections.FixedList(T).on_buf(buf)` and
  `collections.FixedMap(str, V).str_on_buf(entries)` for
  caller-provided storage. Owning containers (`List`, `Map`,
  `String`, `Bytes`) grow through an allocator and are
  must-consume finished by `deinit()`: copying moves, exactly
  one `unsafe { xs.deinit() }` is owed on every exit path
  however allocated (register `defer unsafe { xs.deinit() }`
  after construction; arena-backed containers deinit before
  the arena reset), a by-value parameter takes ownership (bind
  `var local = xs` to finish it), and read-only helpers take
  `*collections.List(T)` or a slice view. Fixed containers
  (`FixedList`, `FixedMap`, `FixedString`, `FixedBytes`) cannot
  grow past their buffer, are copyable, have no `deinit`, and
  convert with `to_owned(alloc)` (annotate the result). A
  must-consume element or map value, including a nested owning
  container such as `List(List(i32))`, is admitted and finished
  recursively at teardown, with checked transfer in (failure
  hands the element back), removal transferring out, replacement
  and clear finishing the old elements, copy-out operations
  rejected, and the element place borrowed through `at` (with
  `swap` to reorder a list); retained optional, error-union, slice, and
  unannotated aggregate forms, must-consume keys, and handles in
  fixed storage stay E0517;
  `io.fixed_writer`/`io.slice_reader` with `fmt.write_str(bd, &w, s)`/`write_i64`
  and `w.write_all(bd, data)`/`r.read_exact(bd, buf)`/`dst.copy_from(bd, src, scratch)`.
  Stream errors are `io.IoError | backdrop.BackdropError`; `fmt.write(bd, writer, ...)`
  is cancellable, `fmt.println` is not.
- Annotate list and map bindings with the full type
  (`collections.List(i32)`, `collections.Map(str, i32)`). Unannotated,
  method calls do not resolve in the current compiler. Annotate
  `collections.Bytes.init(alloc)` results as `collections.List(u8)`.
- Allocators: `mem.heap.fixed` over your buffer, `mem.heap.arena` growing over a
  backing allocator, `mem.heap.page()` for OS pages, `mem.heap.gpa()` the locked
  thread-safe general-purpose allocator, `mem.heap.debug(backing)` for
  contract detection, and `testing.failing(backing, n)` for OOM
  injection. No global allocator. Owners (`Gpa`, `Fixed`, `Arena`,
  `DebugAllocator`, `FailingAllocator`) are move-only and must be
  finished with `unsafe { owner.deinit() }` exactly once or
  transferred; the `mem.Allocator` view is the copyable part.
  Taking a view pins the inline owners to their binding (E0519 on
  a later move); move before taking a view or finish in place.
  `defer unsafe { owner.deinit() }` and the errdefer form finish
  the owner's current state at that exit. Zero owners carry no
  obligation and report out of memory, except zero `Gpa`, which
  panics naming `mem.heap.gpa()`. `fixed`/`arena`/`debug`/`failing`
  owners are single-threaded and do not cross threads; share a
  `gpa` through `thread_safe_allocator()` views while one thread
  keeps the owner. `mem.heap.fixed` and the fixed containers'
  `on_buf` constructors keep a caller alias of the buffer, which
  must outlive the owner or container and its views. Freestanding builds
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
- Status notes: `collections.FixedMap(i64, V).int_on_buf(entries)`
  and `FixedMap(str, V).str_on_buf(entries)` work; other key types
  use `FixedMap(K, V).on_buf`/`Map(K, V).init` with hash and eq
  closures.
  `Map.entries()` is a read-only `[]const Entry(K, V)` view of length
  `cap()` for iteration (live: `used` and not `deleted`); it cannot
  be written through, whole slot or field. `List.view()` stays a
  mutable `[]T`. A view aliases storage until growth quarantines it,
  then it is stale but valid until the unsafe `deinit()`.
  `fmt.buf_print(buf, template, ...)` exists as a compiler-checked
  print form alongside `fmt.format_*` and `fmt.write_*`. Stdout is
  buffered: line-buffered on a terminal, block-buffered otherwise,
  flushed on normal exit, on error return from `main`, and before a
  panic message. `io.stdout()` is a real `Writer` value for
  `write_all(bd, ...)` and a `fmt.write(bd, ...)` target, and
  `io.flush_stdout(bd)` (or the writer's `flush`) pushes buffered
  bytes out before a raw fd write that must not overtake them.
  Stderr is never buffered, and there is no `BufReader` or
  `BufWriter` type in `io` yet. Hosted packages run on Linux; `net`
  does not exist. Do not invent package APIs: if you
  have not seen it in this book, in `stdlib/<pkg>/lib.va` and its `src/` modules, or
  verified it with `va check`, it probably does not exist. An unknown
  import is one clear diagnostic (E0202), and an unknown member is
  E0203; believe them and stop, do not guess a second spelling.

## Tooling facts

- `va` alone prints grouped help and exits 0, inside a package too.
  It never builds. `va ENTRY` builds that entry file, `va build` and
  `va run` build the package entry. `va help <cmd>` is per-command
  help and the authority.
- Package entry resolution: an explicit entry argument wins, then the
  manifest `bin` (executable root) and `entry` (importable module)
  keys, then the convention entry beside the manifest: `main.va`,
  `lib.va`, `index.va`. There is no `src/main.va` or `src/lib.va`
  default; a file under `src/` is the entry only when `entry`/`bin`
  names it. Entry beside `va.toml` with code in `src/` is the
  convention, flat layouts work, and `va package --json` prints
  the resolved root, entry, and bin. `[dependencies]` is third-party
  and local packages only; standard library packages need no
  declaration. `[alias]` is import shorthand with identity unchanged.
  `[link]` holds system libraries, dependency entries honored; never
  write `[native]`.
- Registry: `va publish [--dry-run] [--registry DIR]` writes to a
  local registry directory, consumers resolve version dependencies
  through `VA_REGISTRY`, and `va.lock` pins resolutions with SHA-256
  hashes. There is no hosted registry yet. `va update --registry DIR`
  accepts the flag but does not honor it yet; set `VA_REGISTRY`.
  Path dependencies (`va add NAME PATH`) work end to end; git and
  tarball dependencies are parsed and locked but fetching through
  them is not yet reliable.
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
  `builtin.ptr_bits`, `builtin.simd_bits`, `builtin.cpu_has_fma`,
  `builtin.cpu_has_fp_round`, `builtin.optimize`,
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
  `#[align(16)]`, `#[packed]`, `#[c]`, `#[tag("slow")]`,
  `#[inline]`, `#[inline(always)]`, `#[inline(never)]`, `#[cold]`,
  `#[callconv("...")]`, `#[link("lib")]`,
  `#[must_consume(using = [close])]` on a struct, enum, or type
  function returning one, naming its finishing methods; the
  declaration is validated today, exactly-once enforcement for user
  types is not active yet. They attach to
  declarations. An unknown attribute, or one on the wrong declaration kind,
  is an error. `#[synchronized]` is standard-library-only. Recognized
  but unimplemented attributes (`#[blocking]`, `#[naked]`,
  `#[interrupt]`, `#[no_rt]`, `#[max_stack]`, `#[thread_local]`,
  field `#[align]`, enum `#[repr]`) are compile errors, never ignored.
- Intrinsics: `@import`, `@size_of`, `@int_cast`, `@is_error`, and the rest
  of the closed list in appendix B. An unknown `@name` is E0318. Do not
  invent intrinsics.
- `unsafe { ... }` gates raw pointer dereference, `extern` calls, and
  unchecked intrinsics such as `@ptr_cast` and `@unchecked_index`. Keep the
  block as small as possible. Forgetting it is E0400 naming the operation.
  Safety wording, exact: safe VA code can still double free and use
  freed memory through the manual allocator contract. Never claim
  zero undefined behavior for safe code, in code comments, docs, or
  commit messages. Checked operations panic; ownership is a contract.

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
