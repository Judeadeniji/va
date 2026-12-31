# 08 — Modules and packages

**Status:** Working draft. Nothing here is ratified.

## Scope

How code is split across files, how names are imported and exported, and how
third-party code is fetched and versioned. The manifest schema is sketched here
but not specified.

## Modules

### D-MOD-1 — File is module, directory is package

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Every `.va` file is a module named after the file
(`src/parser.va` → `parser`). A directory with a manifest is a package. The
package's entry module sits beside `va.toml`: `main.va` for executables
and `lib.va` for libraries, unless `entry`/`bin` in the manifest names
another file explicitly. There is no `src/main.va` or `src/lib.va`
default; implementation modules live in `src/`.

**Why.** One rule that maps directly onto the filesystem means there is nothing
to configure and nothing to forget. Large projects get structure from
directories, not from a module declaration syntax.

**Alternatives.** Explicit `module foo` declarations at the top of each file
(Java, Rust's older style). Rejected: a second source of truth that can
disagree with the path.

### D-MOD-2 — Imports are a compiler intrinsic

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `@import(...)` is not a keyword (D-SYN-5); it is a
compiler intrinsic that takes a string literal (not a runtime string) and
returns a module type — essentially a glorified struct of the module's
exported names:

```
const io = @import("std/io")
const fmt = @import("std/fmt")
const geometry = @import("vendor/geometry")

io.println("hi")
fmt.println("{x}")
geometry.area(shape)
```

The binding name is chosen at the call site. The path is relative to the
package root for dependencies and to the current directory for siblings. There
are no wildcard imports and no implicit prelude beyond the language builtins.
`@import` resolves at compile time, so its binding may be `const` (D-VAL-2):
a module namespace is a compile-time constant.

**Why.** Explicit imports make the dependency graph readable in the file
header, and a reader can tell where `area` comes from. Making `import` a
built-in function instead of a statement keeps the item grammar smaller and
allows the binding to use the same `const name = ...` form as every other
compile-time constant. A prelude that injects names is convenient until two
preludes disagree.

**Open sub-questions.** Is there a `use` form to import individual names?
(Proposal: no in v0; qualification is short enough and unambiguous.) Must
`@import(...)` appear at module scope only, or may it also appear in a function
body? (Proposal: module scope only in v0, so the dependency graph is visible at
the top of the file.)

### D-MOD-3 — Visibility

**Accepted (user-ratified 2026-12-21; amended 2026-12-31, decision
0098).** Visibility has two levels. An unmarked declaration or method
stays in its defining module; `pub` makes it usable by other modules.
A package exports only what its entry re-exports, so a `pub` helper in
an internal module is shared inside the package without publishing to
the world. Struct fields differ in one respect: an unmarked field is
visible inside the defining package, because the type can travel
through the entry while its internals must not; a `pub` field is
accessible wherever the type can be named.

```
pub fn parse(...): Ast | error { ... }
pub fn parse_inner(...): Ast { ... }
fn helper(...): void { ... }
```

**Why.** Private by default means the public surface is a deliberate list.
The entry is the package's only export point, so a third level between
module and public was redundant for declarations and methods.

**Alternatives.** Public by default (Go, Python). Rejected: it makes every
internal name part of the API by accident.

### D-MOD-4 — Namespacing

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `@import(...)` is a compiler intrinsic that takes a
compile-time string literal and yields a module value. All references outside
the current module are qualified by the binding name given at the import site:

```
const mem = @import("memory")
mem.allocate(...)
```

There is no glob, no "everything in scope", and no shadowing of an import
binding by a local declaration. Bindings are file-local; re-exporting must be
an explicit declaration. Primitive types and built-in intrinsics are exempt
from qualification (they are always available unqualified). Imports are
allowed at file scope only.

**Why.** Qualification is the cheapest form of documentation. The cost is
typing; the formatter and the language server can help without changing the
semantics.

## Packages

### D-MOD-5 — Manifest and manager

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** A package is described by `va.toml` with name, version, edition, dependencies. Commands: `va new`, `va add`, `va remove`, `va update`, `va build`. Lockfile `va.lock` records resolution (with content hashes) and is committed. Vendoring supported by copying into `vendor/` and pointing path at it. Build is offline; network only in explicit add/update/fetch commands. `@import(...)` names resolve against dependencies declared in va.toml or relative file paths. Resolution deterministic. Open: whether multiple versions of one package may coexist.

**Why.** A manifest plus a lockfile is the minimum for reproducible builds. The
format is TOML because it is boring and already has parsers everywhere.

**Open sub-questions.** Version resolution strategy: minimal version selection
(Go) or highest-compatible (Cargo)? This changes what `va update` means and is
worth its own decision record.

### D-MOD-6 — Versioning

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Full Semantic Versioning 2.0.0: packages are versioned
using full SemVer (X.Y.Z[-prerelease][+build]).

**Pre-1.0 compatibility rules.** For 0.x.y where x > 0, minor bumps
(0.2.0 → 0.3.0) are treated as breaking and patch bumps (0.2.1 → 0.2.2) as
compatible. For 0.0.z, every patch bump is breaking.

**Opt-in pre-releases.** Standard version constraints (such as ^1.2.0 or ^0.3.0)
never resolve to a pre-release version (1.3.0-alpha.1, 2.0.0-rc.1) unless the
consumer explicitly opts into a pre-release constraint on that exact X.Y.Z tuple.
Pre-release ordering follows strict SemVer 2.0.0 numeric and ASCII precedence rules.

**Build metadata immutability.** Build metadata carries zero precedence weight
per SemVer 2.0.0. Each X.Y.Z[-prerelease] tuple identifies a single immutable
release—republishing the same version tuple with different +build metadata is
rejected, and lockfiles verify integrity via cryptographic content hashes rather
than +build tags.

**Separate language editions.** The language versions separately from packages
(see 18-specification-and-ecosystem.md). A package declares its minimum language
edition in its manifest, is compiled under its own declared edition during from-
source target builds (D-CMP-5), and has its edition requirement checked upfront
by the resolver before building.

**Yanked versions.** Yanked versions are excluded from fresh dependency
resolution and lockfile updates, but remain resolvable when already pinned in an
existing lockfile (with a warning).

**Why.** Full SemVer 2.0.0 gives consumers unambiguous compatibility, pre-release
isolation, and artifact-immutability guarantees, while separating language editions
prevents package versions from being coupled to compiler releases.

### D-MOD-7 — Module structure

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** A module is a directory containing `index.va`. Only
`index.va` is importable from other modules; other files in the directory are
private. The compiler follows imports from the entry file; files that nothing
imports are not compiled. `./x` resolves to `x.va` or `x/index.va`; both
existing is an error. Relative imports may use `../` but cannot leave the
package root. A directory with `index.va` is a module and may contain
submodules. This replaces the "package or folder, never both" rule in D-STD-1.
`*_test.va` files are white-box, found by name, and compiled only by `va
test`. Import cycles are a compile error, including through test files.

Examples: `examples/` are compiled by `va build --examples` and `va test`,
so they don't rot, and they aren't part of a normal build. `vendor/` is
committed and contains vendored dependencies. The build output folder
(`build/`) is not committed. `docs/` has no meaning in v0 and is dropped
from the layout.

### D-MOD-8 — Single-file programs

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** A single `.va` file with a `main` function runs
with `va run file.va` and builds with `va build file.va`, with no manifest.
Same language rules as a package: there is no relaxed script mode. Only
standard packages can be imported — no dependencies, lockfile, or network
access. Only the named file is compiled; sibling `.va` files in the directory
are ignored. Build output goes to a cache directory, never beside the source.
Target defaults to the host, and `--target` overrides it. A leading `#!` line
is allowed and ignored.

## Open questions

- **Q-MOD-1** (Closed 2026-12-20 by D-MOD-9; final 2026-12-21) Is there a registry, and who runs it? Git URLs + content-addressed tarballs in v0.1; an official VA-operated central metadata index (`pkg.va-lang.org`) at 1.0, backed by SHA-256 lockfile hashes (D-MOD-6) and local `vendor/` mirrors (D-MOD-5).
- **Q-MOD-2** (Closed 2026-12-20 by D-MOD-10) Can two packages export the same module name, and how is the collision reported? Allowed — each package has an isolated root namespace. Imports always qualify through the consumer's local dependency alias in `va.toml` (`dep_a.net.Socket` vs. `dep_b.net.Socket`). Duplicate dependency aliases in the same manifest fail with a compile-time manifest error (E00xx).
- **Q-MOD-3** (Closed 2026-12-20 by D-MOD-11) Are dependencies allowed to be conditional on the target platform? Supported in `va.toml` via target predicates (`[target.'cfg(os = "linux")'.dependencies]`) evaluated against the active target description (D-CMP-5). Lockfiles resolve and pin all target branches in a single unified lockfile.
- **Q-MOD-4** (Closed 2026-12-20 by D-MOD-12; section renamed 2026-12-30 by decision [0095](decisions/0095-link-section-rename.md)) Is there a build script hook (`build.va`), or is the build declarative only? No arbitrary `build.va` script execution during builds. Keep `va.toml` declarative: code generation and asset embedding use sandboxed comptime (Q-MET-3), and linking uses the declarative `[link]` manifest section (`assembly`, `libs`, and later `objects`) or checked-in bindings. `[native]` is the old name, ruled renamed to `[link]` on 2026-12-30; the rename is not implemented yet and the compiler still accepts only `[native]` today. New work must not use `[native]`.
- **Q-MOD-5** (Closed 2026-12-20 by D-MOD-13) How are circular imports handled — error, or lazily resolved? Package cycles are a hard error (strict package DAG per D-MOD-1). Within a single package, mutually recursive types and functions across modules are allowed (D-FUN-9), while circular comptime constant dependencies fail with a cycle trace (D-DIA-1).

## Cross-references

- Test discovery: [14 Tooling](14-tooling.md).
- Versioning policy for the language: [18 Specification](18-specification-and-ecosystem.md).
- Visibility of `extern` declarations: [11 Systems access](11-systems-access.md).
