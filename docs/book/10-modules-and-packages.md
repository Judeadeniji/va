# Modules and packages

Every program so far has lived in one file. Real programs split code
across files, reuse libraries, and pin the versions they depend on.
VA has three levels for that: a file is a module, a directory with a
manifest is a package, and packages depend on other packages through
the manifest. There is no module declaration syntax to keep in sync
with the filesystem. The path is the name.

This chapter covers imports, visibility, the `va.toml` manifest,
dependencies, and publishing. Type functions from
[Chapter 9](09-type-functions-and-comptime.md) cross modules like
other exported items; that chapter shows a two-file example.

## Imports are const values

You have already seen the import form in every program that prints:

```va-fragment
const fmt = @import("fmt")
```

`@import` is a compiler intrinsic. It takes a string literal, never a
runtime string, and returns the module as a value: a namespace of the
module's exported names. You bind it with `const`, under a name you
choose, and reach its members through that name: `fmt.println(...)`.
Imports are resolved at compile time, so the binding is a compile-time
constant like any other `const`.

Standard library packages use short top-level paths. It is
`@import("fmt")`, `@import("collections")`, `@import("thread")`. Fifteen
packages exist, all toured in chapter 11. Eleven can be imported in a
freestanding build (`mem`, `heap`, `collections`, `sync`, `backdrop`,
`io`, `fmt`, `math`, `time`, `string`, and `testing`), although some
operations inside them, such as the page allocator and the clocks, are
hosted. Four are hosted only and are rejected in a freestanding build:
`fs`, `os`, `process`, and `thread`. There is no
`std.` prefix to type, and no wildcard import that dumps names into
your file. Every name from another module is qualified by its import
binding, so a reader can always tell where a name came from. There is
also no prelude injecting names: if a file uses `fmt`, the import is
at the top of the file.

The binding name is yours. Nothing requires it to match the package:

```va
const fmt = @import("fmt")
const h = @import("./helper")
const io = @import("io")

fn main(): void | io.IoError {
    fmt.println("{}", [h.answer()])?
    return
}
```

The program above is one file of a two-file example. The second file,
`helper.va`, sits beside it:

```va
pub fn answer(): i32 {
    return 42
}
```

Output:

```text
42
```

## Local modules

A relative path imports a sibling file. `@import("./helper")` loads
`helper.va` in the same directory as the importing file. The `.va`
extension is left off. A directory can also be a module:
`@import("./geo")` loads every selected `.va` file in the directory as
one module. If the directory is a package (it has a `va.toml`), the
entry is the file the manifest resolves: `entry` or `bin` when
declared, else the convention entry beside the manifest, `lib.va`
for a library or `main.va` for a program. There is no `src/lib.va`
default. The flat files in `src/` group with that entry as the rest
of the package module. A plain directory without a manifest loads
the files directly in it, with `index.va` as the primary file when
present. The standard library packages declare `entry = "lib.va"`
in `va.toml`: the entry sits at the package root next to the
manifest, implementation modules live in `src/`, and the entry
re-exports their public declarations, so consumers import one name
and never a submodule path. File name suffixes select
target variants inside the directory exactly as they do for a stem
import; chapter 13 covers the suffix rules. If both `geo.va` and the
`geo/` directory exist, the import is ambiguous and the compiler
refuses to guess: remove or rename one of them.

Files that nothing imports are not compiled. The compiler follows the
import graph from the entry file, so a stray file in the directory
costs nothing and breaks nothing.

Import cycles are an error. If `main.va` imports `a.va` and `a.va`
imports `main.va` back, the compiler says so and suggests the fix:

```text
error[E0203]: these files import each other in a circle involving
main.va. Break the circle by moving the shared code into a third file
```

Move the shared code into a third file that both can import. That is
almost always the right shape anyway.

## Visibility: pub and unmarked

Everything in a module is private unless marked `pub`. In the example
above, `answer` is exported because it is declared `pub fn`. Remove
the `pub`, rename it to `secret` in `helper.va` beside the program,
and the import still works, but the member does not:

```va-fragment
const helper = @import("./helper")

fn main(): i32 {
    return helper.secret()
}
```

```text
error[E0202]: `secret` is not `pub`, so it stays inside its defining
module. Mark it `pub` there if other modules need it
```

Private by default means the public surface of a module is a deliberate
list. Internal helpers stay internal, and renaming one cannot break
another file.

Sharing across your own files is just `pub`. That does not promise
it to the world: a package exports only what its entry re-exports,
so a `pub` helper in an internal module is visible to the package's
modules and invisible to packages that depend on yours:

```va
const fmt = @import("fmt")
const helper = @import("./helper")
const io = @import("io")

fn main(): void | io.IoError {
    fmt.println("{}", [helper.answer()])?
    return
}
```

with `helper.va` beside it:

```va
pub fn answer(): i32 {
    return 42
}
```

Output:

```text
42
```

Another package cannot make that call at all: it imports the entry,
and the entry does not re-export `answer`, so the name does not exist
for it. Methods follow the same rule (Chapter 6): an unmarked method
works only in its defining module, and a `pub` method travels with
its type wherever the type is exported.

Visibility is per item, and for struct fields it is per field
(Chapter 6). Fields are the one difference: an unmarked field is
visible inside the defining package, not just the defining module,
because the type can travel through the entry to other packages
while its internals must not. A `pub struct` with unmarked fields
can be named and passed around by other packages, but only the
defining package can look inside. That is how you build a type with
invariants.

## When imports go wrong

Three import mistakes cover most of what you will see.

An import that resolves to nothing: no such file, no dependency in the
manifest, no standard library package of that name.

```text
error[E0202]: unknown import "nope" from main.va: no such file, manifest dependency, [alias] target, or stdlib package. Check the path, or declare it in va.toml
  --> main.va:1:22
  |
1 | const nope = @import("nope")
  |                      ^^^^^^
```

The caret sits on the path string, not on the binding name, and the
editor squiggle covers the same string.

A member that does not exist on a module that does:

```text
error[E0202]: module `os` has no member `args`
```

Check the spelling, and check that the member is `pub` in its module.
A private member produces the private diagnostic from the previous
section instead, so the two cases are easy to tell apart.

A local file shadowing a standard library package. If your directory
contains `fmt.va` and some file writes `@import("fmt")`, the compiler
refuses to guess which one you meant:

```text
error[E0202]: import "fmt" is ambiguous: the local file fmt.va shadows
the standard library package of that name. Rename the local file, or
import it by its relative path ("./fmt")
```

Rename the local file. Shadowing the standard library is a trap for
every future reader of the code, including you.

## Re-exports and diamond imports

A module can re-export another module by binding its import with
`pub const`. Importers then reach through it:

```va
const fmt = @import("fmt")
const middle = @import("./middle")
const io = @import("io")

fn main(): void | io.IoError {
    fmt.println("{}", [middle.inner.answer()])?
    return
}
```

with `middle.va` and `inner.va` beside it, two more files of the same
example:

```va
pub const inner = @import("./inner")
```

```va
pub fn answer(): i32 {
    return 42
}
```

Output:

```text
42
```

This is how a package presents one entry module that gathers its
parts: the entry module re-exports the submodules that make up the public
API, and the rest stay private.

A module can also re-export a single declaration. The re-exported
name is another name for the original declaration, not a copy:
functions, structs, enums, error enums, type aliases, constants
(including `comptime const` aggregates), generic functions, and type
functions all keep their original identity, so a value built through
one name is usable through the other with no conversion. Renaming on
re-export is allowed and changes nothing about identity, and chains
of re-exports resolve to the original declaration.

```va
const fmt = @import("fmt")
const middle = @import("./middle")
const io = @import("io")

fn main(): void | io.IoError {
    const p: middle.Pt = middle.Point { x: 20, y: 22 }
    fmt.println("{}", [p.x + p.y + middle.answer() - 42])?
    return
}
```

with `middle.va` and `inner.va` beside it:

```va
const inner = @import("./inner")

pub const Point = inner.Point
pub const Pt = inner.Point
pub const answer = inner.answer
```

```va
pub struct Point {
    pub x: i32,
    pub y: i32,
}

pub fn answer(): i32 {
    return 42
}
```

Output:

```text
42
```

Re-export cannot widen visibility. Publishing a declaration requires
it to be `pub` where it is defined; re-exporting an unmarked
declaration as `pub` is an error naming the fix. Methods on a
re-exported type are reached exactly as through the defining name.

Diamond imports are fine. If `a.va` and `b.va` both import
`shared.va`, and `main.va` imports both, there is one `shared` module,
not two copies:

```va
const fmt = @import("fmt")
const a = @import("./a")
const b = @import("./b")
const io = @import("io")

fn main(): void | io.IoError {
    fmt.println("{}", [a.value() + b.value()])?
    return
}
```

with `a.va`, `b.va`, and `shared.va` beside it:

```va
const shared = @import("./shared")

pub fn value(): i32 {
    return shared.base()
}
```

```va
const shared = @import("./shared")

pub fn value(): i32 {
    return shared.base()
}
```

```va
pub fn base(): i32 {
    return 21
}
```

Output:

```text
42
```

## Packages and the manifest

A package is a directory with a `va.toml` manifest. Create one with
`va new`, or turn the current directory into a package with `va init`:

```sh
va new myapp
cd myapp
va run
```

`va new` creates `va.toml`, an entry `main.va` beside it, and an empty
`src/` directory for the package's other modules. The manifest
looks like this:

```toml
name = "myapp"
version = "0.1.0"
edition = "2026"

[dependencies]
```

- `name` is the package name. It is how other packages import yours.
- `version` is a semantic version: major, minor, patch. Before 1.0, a
  minor bump may break compatibility and a patch bump may not.
- `edition` is the language edition the package is written against.
  The language versions separately from packages, so a package keeps
  compiling under the rules it declared.
- `[dependencies]` lists the third-party and local packages yours
  depends on. It starts empty. Standard library packages are never
  declared here: `@import("mem")` and the rest resolve by name with
  no manifest entry, and a dependency entry named like a standard
  library package is an error.

The manifest says where the package starts. `entry` is the module
other packages import, `bin` is the executable root, and they can be
different files in one package:

```toml
entry = "lib.va"
bin = "main.va"
```

System libraries linked into the final binary are declared under
`[link]`:

```toml
[link]
libs = ["m"]
```

Dependency packages' `[link]` entries are honored too, not only the
root package's, so a library that needs a system library cannot
silently fail to link in its consumers. The old spelling `[native]`
is an error naming the fix: rename the section to `[link]`.
Assembly files and prebuilt objects under `[link]` are planned, not
implemented; `libs` is the only key today.

Lint levels for the package are declared under `[lint]`, one family
per key with a level of `allow`, `warn`, `deny`, or `forbid`:

```toml
[lint]
naming = "warn"
unused = "deny"
```

Naming conventions are off unless a package turns them on here.
Chapter 15 has the family list and the precedence rules. In the
editor, `va.toml` completes and diagnoses itself from the same
schema the compiler checks against, and editing `[lint]` re-levels
diagnostics live; see chapter 14.

The manifest is TOML, parsed as TOML: literal and multiline strings,
dotted keys, quoted keys, arrays spanning lines, and comments after a
value all mean what they mean in TOML. A manifest that is not valid
TOML, a duplicate key or table for example, is an error naming the
line and column. Keys the schema does not know warn instead, and
`x-` extension keys are ignored, so tools can keep their own data in
the manifest.

The convention is entry files beside `va.toml` with implementation
modules in `src/`. Without `entry` or `bin`, the convention entry
beside the manifest applies: `main.va`, `lib.va`, then `index.va`.
There is no `src/main.va` or `src/lib.va` default; a file under
`src/` is the entry only when `entry` or `bin` names it explicitly,
as in `bin = "src/main.va"`. Flat directories still work. Without
`bin`, the entry is the
executable only when it defines `main`; otherwise the package is
library-only and `va run` says so. `va package --json` prints the
resolved root, entry, and bin. Unknown manifest keys warn with a
spelling suggestion; tool keys starting with `x-` are ignored.
The standard library packages each have their own `va.toml` with no
dependency entries: they import each other by name, the same way
your code imports them. A single `.va` file with a `main` function also runs without
any manifest, as every example so far has; you only need a package
when you want dependencies or a library others can import.

## Dependencies

The everyday dependency is a path dependency: another package on disk.
Suppose `../greeter` is a library package whose entry exports
an `answer` function. Add it and import it by name:

```sh
va add greeter ../greeter
```

`va add` writes the dependency into `va.toml` and records it in the
lockfile:

```toml
[dependencies]
greeter = { path = "../greeter" }
```

Now `@import("greeter")` resolves to that package's entry module.
The dependency key is an alias local to your manifest: it may differ
from the package's own name, which is how two packages with the same
name coexist under different aliases. The alias may not be a standard
library package name, because that name already means the standard
library package. Imports reach the entry only,
never files inside the package. Relative imports stay inside one
package; a nested `va.toml` starts a new package that must be declared
as a dependency to import.

```va-fragment
const fmt = @import("fmt")
const io = @import("io")
const greeter = @import("greeter")

fn main(): void | io.IoError {
    fmt.println("{}", [greeter.answer()])?
    return
}
```

This program prints `42` when `greeter` exports an `answer` returning
42. It is shown as a fragment because it needs the second package
beside it; the path dependency round trip above is the way to run it.

## Import aliases

`[alias]` shortens a long import path. It is separate from
`[dependencies]`: dependencies bring in third-party and local
packages, standard library packages need no declaration at all, and
an alias only gives a package, module, or folder a shorter spelling:

```toml
[alias]
utils = "src/shared/deep/utils"
shared = "./src/shared"
memory = "mem"
```

Now `@import("utils")`, `@import("shared")`, and
`@import("memory")` mean exactly the long forms. The target keeps
its identity: a `memory.AllocError` is a `mem.AllocError`, because
the alias is only a spelling. A folder target means its `index.va`,
or the entry of the package rooted there when the folder has its
own `va.toml`. Aliases may chain to other aliases. An alias may not
shadow a standard library name, repeat, collide with a dependency
name, or refer to itself; each of those is an error naming the fix.

Targets are read relative to the manifest that declares them, and
an alias may point across a package boundary, because the manifest
is the declaration that sanctions the crossing. A relative import
written in source still may not cross. This is how a package gives
a sibling package a short name, for example inside the standard
library itself:

```toml
# stdlib/fmt/va.toml
[alias]
helper = "../collections/lib.va"
```

Now `@import("helper")` in `stdlib/fmt/lib.va` means the
`collections` package, with the same identity as
`@import("collections")`: a `helper.List` is a `collections.List`,
not a second copy of the file. Spelling the target as the package
name, `helper = "collections"`, means the same thing. An alias
only applies to files in the package whose `va.toml` declares it,
so one package's aliases never change what another package's
imports mean. If the target does not exist, the error names the
alias declaration in `va.toml` rather than reporting an unknown
import.

In the editor, hovering an aliased import says so: the hover names
the target and the declaration, as in "Alias for `backdrop`,
declared in `va.toml` `[alias]`: `helpers = "backdrop"`", above the
module's members. The inlay hint stays plain `: module`, aliased or
not. Ctrl-click splits three ways: the binding at a use goes to the
`const h = @import("helpers")` line, the import string goes to the
module file itself, and a member such as `h.Backdrop` goes to that
member's definition. The alias changes the spelling only, never
where definitions live.

The lockfile, `va.lock`, records exactly what was resolved, with a
SHA-256 content hash per dependency:

```text
# va.lock v2 - generated by va update; do not edit. Hashes are SHA-256.
greeter 0.1.0 path:../greeter sha256:<full 64-digit hash>
```

Commit `va.lock`. It is what makes a build reproducible: the same
manifest and lockfile resolve to the same code, and the hash proves
the code did not change under you. If the code on disk no longer
matches the lockfile, the build stops and tells you to run
`va update` rather than silently using different code. `va update`
re-resolves dependencies and rewrites the lockfile. `va remove NAME`
drops a dependency from both files. Path dependencies and a local
registry directory need no network. Dependencies fetched from a git
remote, a tarball URL, or an HTTP registry are downloaded into a
local cache under `.va-deps/`; `va update` is the command that
fetches them, and a later build reuses the cache, although resolving
a version dependency against an HTTP registry can still contact that
registry during `va run`.

Other dependency forms exist in the manifest. A version dependency,
`greeter = "0.1.0"`, resolves from a registry (next section). A git
dependency must pin a revision or tag, because an unpinned branch
would make builds unreproducible, and the compiler says so if you
leave it out:

```toml
greeter = { git = "https://example.com/greeter.git", rev = "<commit sha>" }
```

A tarball dependency names a URL and the SHA-256 of the archive, so
the download can be verified before it is trusted:

```toml
greeter = { url = "https://example.com/greeter.tar.gz", sha256 = "<hash>" }
```

All of these forms work end to end today: path, version, pinned git,
and hashed tarball dependencies resolve, lock, fetch, and import. The
pin and the hash are the point. They are what let `va.lock` prove the
code you built against is the code you resolved.

## Publishing and the registry

`va publish` publishes your package to a registry. Always look before
you leap:

```sh
va publish --dry-run
```

```text
dry run: would publish greeter 0.1.0 (2 files, hash <full hash>) to
<package directory>/registry/greeter/0.1.0
lib.va
va.toml
```

The dry run lists exactly which files would be published and the
content hash they produce, and writes nothing. When it looks right,
publish for real, optionally choosing the registry directory:

```sh
va publish --registry ../registry
```

A registry is a directory laid out by name and version:
`registry/greeter/0.1.0/` holds the published `va.toml` and sources.
A consumer declares a version dependency and points the toolchain at
the registry with the `VA_REGISTRY` environment variable:

```sh
VA_REGISTRY=../registry va update
VA_REGISTRY=../registry va run
```

`va update` resolves `greeter = "0.1.0"` from that registry and locks
it with its hash, the same as a path dependency. If the version is
not in the registry, the error tells you where it looked and what to
do: publish it there, set `VA_REGISTRY`, or use a path dependency.

The registry can also be served over HTTP. Point `VA_REGISTRY` at an
`http://` or `https://` registry you operate, and `va publish
--registry <url>` uploads the package archive there while consumers
resolve and download it through the same variable. A reference
registry server ships with the toolchain sources for self-hosting
and testing.

Status note: there is no official hosted registry yet; that
deployment comes later, so do not expect a public registry to
publish to or resolve from today. The supported routes are path
dependencies, git and tarball dependencies, a local registry
directory, and a registry you host yourself. One known rough edge:
`va update --registry DIR` accepts the flag but does not honor it
yet, so use `VA_REGISTRY` as shown above, for both `va update` and
`va run`.

Migrating a package written against older forms (entry under
`[package]`, a `[native]` section, standard library packages declared
as dependencies, owner-prefixed method definitions) is covered by
the package migration notes in `docs/package-migration.md` in the
compiler repository, with the boundary version where each warning
becomes an error.

## Common mistakes

- Forgetting `pub` and then wondering why the member is invisible. The
  diagnostic names the module and the fix.
- Importing a sibling without the relative path. `@import("helper")`
  looks for a dependency or standard library package;
  `@import("./helper")` is the file beside you.
- Naming a local file after a standard library package, such as
  `fmt.va`. The compiler calls it ambiguous; rename the file.
- Editing `va.lock` by hand. It is generated; change `va.toml` and run
  `va update`.
- Depending on a git branch without a pinned `rev` or `tag`. Pin it,
  or the build is not reproducible and the compiler refuses.
- Forgetting `pub` on a generic function another module should
  instantiate. Type functions cross module boundaries like other
  items (Chapter 9), so they follow the same visibility rules:
  private until exported.

## Summary

- A file is a module, a directory with `va.toml` is a package, and
  `@import` binds a module as a `const` value under a name you choose.
- Standard library paths are short: `@import("fmt")`, never a `std.`
  prefix. Local files use relative paths: `@import("./helper")`. A
  directory module loads its selected files as one module, through
  the entry beside its `va.toml` in a package, or `index.va` in a
  plain directory.
- Everything is unmarked unless marked `pub`: declarations and
  methods stay in their defining module, fields stay in their
  defining package. A package exports only what its entry
  re-exports, so `pub` inside the package is not public API.
- Unknown imports, unknown members, private members, ambiguous
  shadowing, and import cycles each have a diagnostic that names the
  problem and the fix.
- Re-export a module with `pub const inner = @import("./inner")`.
  Diamond imports share one module instance. Type functions cross
  too, including through re-exports: `helper.max(i32, ...)`,
  `helper.List(i32)`, and methods, ordinary and generic, with dot
  syntax (Chapters 6 and 9).
- All fifteen standard library packages import by short name with no
  `std.` prefix: eleven import in freestanding builds, and `fs`, `os`,
  `process`, and `thread` are hosted only (chapter 11).
- `va new` and `va init` create packages: `va.toml`, entry beside it,
  code in `src/`. The manifest carries name, version, edition,
  `entry`/`bin`, `[dependencies]` for third-party and local packages
  only, `[alias]` import shorthand, and `[link]` system libraries.
  Standard library packages need no declaration. With no file
  argument, `bin` runs the program and `entry` is the module
  dependencies import; without either key the defaults apply.
- `va add NAME PATH`, `va remove NAME`, and `va update` manage
  dependencies. Path, version, pinned git, and hashed tarball
  dependencies all resolve and import. `va.lock` pins resolutions
  with SHA-256 hashes; commit it.
- `va publish --dry-run` previews a publish; `va publish --registry
  DIR` writes to a local registry, or uploads to an HTTP registry you
  host, and consumers resolve version dependencies through
  `VA_REGISTRY`. No official hosted registry yet.

## Exercises

1. Split a program you wrote earlier into `main.va` and `helper.va`.
   Make one helper function `pub` and one unmarked. Call both from
   `main.va` and read the diagnostic.
2. Create two packages with `va new`, turn one into a library with
   `entry = "lib.va"` in its `va.toml`, and depend on it from the
   other with `va add`. Check what landed in `va.toml` and `va.lock`,
   then run `va package --json` in both.
3. Publish your library to a local registry with
   `va publish --registry ../registry`, switch the consumer to a
   version dependency, and resolve it with `VA_REGISTRY` set.
4. Create an import cycle between two files on purpose, then break it
   the way the diagnostic suggests.
