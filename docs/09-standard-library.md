# 09 — Standard library

**Status:** Working draft. Nothing here is ratified.

## Scope

What ships with the compiler, how it is organized, and what is in the first
release. The standard library is where a language's taste becomes visible, so
this document is as much about what is *not* included.

## Organization

### D-STD-1 — Namespaces and naming

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Standard packages use short lowercase names imported by plain path (@import("mem")). Nested paths are allowed, slash-separated (@import("encoding/json")). Nesting is organizational only, with no implicit access between parent and child. Only leaf paths are importable. A path is either a package or a folder, never both. Standard root names are reserved and cannot be declared as dependencies in nyx.toml. Relative file imports must start with ./ or ../. Anything else is a package path.

| Package | Contents |
| --- | --- |
| `mem` | allocation helpers, copy/set, alignment, `size_of` |
| `fmt` | formatting and parsing of text |
| `io` | readers, writers, buffered streams, stdio |
| `fs` | files, directories, paths |
| `math` | numeric functions, constants, integer helpers |
| `time` | instants, durations, clocks, calendar |
| `os` | arguments, environment, exit, processes, signals |
| `collections` | `Bytes`, `String`, `IntList`, `PtrList`, `StrMap` |
| `string` | UTF-8 validation, iteration, case, search |
| `sync` | threads, mutexes, atomics, channels |
| `testing` | assertions and test utilities |
| `debug` | stack traces, hex dumps |

There is no `std` root namespace. Standard package names are reserved and cannot be declared as dependencies in `nyx.toml`. Naming: types are `PascalCase`, functions and variables `snake_case`, error tags `PascalCase`, constants `SCREAMING_CASE`.

### D-STD-2 — Concrete collections

**Proposed (2026-12-20).** With no generics (D-TYP-21), the standard library ships a small
set of concrete container types rather than `Vec(T)` and friends:

| Type | Contents |
| --- | --- |
| `Bytes` | growable `[]u8`, the primitive every other container builds on |
| `String` | growable UTF-8 text, a typed view over `Bytes` |
| `IntList` | growable `i64` |
| `PtrList` | growable `*anyopaque`, typed access only through an explicit cast |
| `StrMap` | `str` → `usize` open-addressing map, for interning and symbol tables |

Every container takes an `Allocator` at construction and exposes `deinit`.
There is no global default allocator.

**Why.** This is the cost of D-TYP-21, paid honestly. A growable sequence of a
user type is built from `Bytes` with typed accessors, or stored as indices into
an arena. When generics arrive, `Vec(T)`, `HashMap(K, V)` and `Deque(T)`
replace these as thin aliases and the concrete types become their default
instantiations.

**Alternatives.** Keep generic-looking containers as compiler magic. Rejected:
magic containers are generics with the syntax hidden, and the hidden version
has worse error messages.

**Open sub-questions.** Does the standard library itself use `Bytes` directly
for its internal buffers, or does it grow its own private types? (Proposal:
`Bytes`, so the containers used by user code are the ones exercised by the
library.) Is a hash function a parameter, or fixed? (Proposal: fixed in v0.)

### D-STD-3 — String library

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `str` is the immutable UTF-8 slice from the language. `String` is
the growable form. The `string` package provides iteration by code point, validation,
case mapping for ASCII, and search. Grapheme cluster segmentation and full
Unicode case mapping are out of scope for v0.

**Why.** Unicode is a deep well. Shipping UTF-8 correctness (validation,
iteration, slicing at boundaries) without shipping a full ICU replacement is
the right first release.

**Open sub-questions.** Does slicing a `str` at a non-boundary panic or
produce an error? (Proposal: panic, with `std.text.slice_bytes` for the
deliberate byte-level case.)

### D-STD-4 — Formatting

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `std.fmt` uses brace placeholders, checked at compile time when
the format string is a literal:

```
fmt.println("{name} is {age} years old")
fmt.print("{x:08x}\n", [value])
```

Named placeholders bind to locals in scope; positional ones take an argument
tuple. A non-literal format string is a runtime-parsed, dynamically checked
form.

**Why.** Compile-time checking of the common case removes the entire class of
format-string crashes while keeping dynamic formatting possible.

**Open sub-questions.** Is the argument tuple syntax (`[...]`) acceptable, or
should named-only formatting be the rule? (Closed: both accepted; named is the
documented default.)

### D-STD-5 — I/O

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `Reader` and `Writer` are interfaces expressed as nominal structs
of function pointers, mirroring `Allocator`:

```
struct Writer {
    write: fn(self: *Writer, bytes: []u8): usize | error
}
```

`std.io` provides buffered wrappers, `read_all`, `write_all`, and the three
standard streams. There are no global `print` functions outside `std.fmt`.

**Why.** Interface-by-vtable keeps the language free of traits and makes the
I/O abstraction explicit and cheap.

**Open sub-questions.** Is `io.Writer` generic over the error set, or does it
use a fixed one? (Proposal: fixed, because generic error sets would infect
every signature.)

### D-STD-6 — Files and paths

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Paths are `str`. `std.fs` provides open/read/write/stat/remove/
rename, directory iteration, and `read_file`/`write_file` convenience
functions. Errors are variants of the error-set enum (`FsError.FileNotFound`,
`FsError.PermissionDenied`, ...). Paths are not normalized implicitly.

**Why.** Implicit normalization is where "works on my machine" comes from.

### D-STD-7 — Math

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `std.math` covers integer helpers (`abs`, `min`, `max`, `gcd`,
`pow` for integers), float functions (`sqrt`, `sin`, `cos`, `exp`, `log`,
`floor`, `ceil`, `round`, `fma`), and constants (`pi`, `e`, `inf`, `nan`).
Functions are generic over integer and float types where it makes sense.
A native Nyx port of libm replaces linking libm at runtime.

**Open sub-questions.** Does `std.math` link libm, or does it require compiler
builtins? (Closed: Nyx writes its own libm port natively in Nyx.)

### D-STD-8 — Time

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The `time` package provides `Instant` (monotonic),
`Duration`, `Clock` for wall time, and `DateTime` for UTC plus an explicit
offset. No timezone database in v0. Instant and Duration are core and work
freestanding; Clock is hosted-only or takes its time source as a passed-in
value.

**Why.** A timezone database is a data-maintenance commitment; an explicit
offset covers most programs and does not lie about DST.

### D-STD-9 — OS interface

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `std.os` provides `args()`, `env(name)`, `exit(code)`,
`getenv(name)`, process spawn, and signal handling as a later addition.
`std.os` is the only place that assumes a platform; everything above it is
portable. Arguments and environment values are raw platform strings (OsString).
Conversion to `str` is explicit and returns an error on invalid UTF-8; lossy
conversion is a separately named function. Functions that return OS strings or
convert encodings take an allocator or caller buffer; none allocate implicitly.
Signal handling and process spawn are out of v0. `exit()` terminates immediately
and does not run pending defer blocks. Returning from `main` is the orderly path
and runs defer normally. Document that buffered output must be flushed before
`exit()`.

### D-STD-10 — Scope of v0.1

**Proposed (2026-12-20).** The first release ships only:

- `fmt` (print, println, basic placeholders)
- `io` (stdio only)
- `fs` (read_file, write_file, open, close)
- `mem` (copy, set, zeroed, allocator helpers)
- `math` (integer helpers, basic floats)
- `os` (args, env, exit)
- `testing` (assert, expect_eq)

Collections, text beyond ASCII, time, sync, and processes come after the
compiler can compile itself enough to be useful.

**Why.** Every library module is a maintenance surface. The v0.1 set is what
the example programs in [00](00-vision.md) and the test suite actually need.

## Open questions

- **Q-STD-1** (Closed 2026-12-20 by D-ECO-5, D-ECO-6) std ships with the toolchain and follows the 1.x additive / edition-gated compatibility policy.
  independently? Independent versioning allows fixes without a language
  release but complicates compatibility promises.
- **Q-STD-2** Does `std` use the same package mechanism as user code (i.e. is
  it just a vendored package), or is it special-cased in the compiler?
  (Proposal: same mechanism, special-cased only for prelude-free bootstrapping.)
- **Q-STD-3** Are there `no_std` builds where `std` is absent entirely?
- **Q-STD-4** (Closed 2026-12-20 by D-ECO-7) Deprecated items remain for at least one minor release (or until the next edition post-1.0) with a warning naming the replacement or rationale.
  deprecate for one minor release, remove in the next major.)
- **Q-STD-5** Does the library expose raw syscalls, or only portable
  interfaces?

## Cross-references

- Allocator interface: [07 Memory](07-memory.md).
- Format string checking: [13 Metaprogramming](13-metaprogramming.md).
- Test framework: [14 Tooling](14-tooling.md).
- Platform assumptions: [11 Systems access](11-systems-access.md).
