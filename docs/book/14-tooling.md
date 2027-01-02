# Tooling

One binary, `va`, is the whole toolchain: compiler, test runner, formatter, linter, documentation
generator, language server, and package manager. No required plugins, no separate build tool.
Appendix C is the compact reference; `va help <command>` is the authority for your binary.

## Help is grouped by intent

Bare `va` prints help. So do `va help`, `va -h`, and `va --help`. The command list is grouped by
what you are trying to do, not alphabetically. In outline:

```text
Usage:
  va <command> [arguments] [options]
  va [ENTRY]            build the package entry (or ENTRY)

Project:      new, init
Compile:      build, run, check, test, bench
Source tools: fmt, fix, lint, doc, dump, lex, explain, lsp
Packages:     add, remove, update, publish
Meta:         completions, env, targets, help, version
```

Every command has its own help page with usage, examples, grouped options with defaults marked, and
exit codes: `va help build`, `va build --help`, and `va build -h` are equivalent.

An unknown command prints the grouped help, then a one-line error, and exits with code 2. Close
spellings get a suggestion:

```text
error: unknown command `biuld`. Did you mean `build`?
Try `va help` for the list of commands.
```

One form is not a command at all: `va ENTRY` builds that entry file, exactly like `va build
ENTRY`. Bare `va` prints help and exits 0, inside a package as well as outside one; it does not
build the package entry in this version, whatever the usage line's second form suggests. Use
`va build` for that.

## Global options

These options exist on every command:

| Option | Meaning |
| --- | --- |
| `--color <auto\|on\|off\|always\|never>` | Color output. Default `auto`. `on` means `always`, `off` means `never`. |
| `--message-format <human\|json>` | Diagnostic and output format. Default `human`. |
| `--json` | Shorthand for `--message-format=json` where JSON output exists. |
| `-v`, `--verbose` | Show progress and timing. |
| `-q`, `--quiet` | Suppress informational output and warnings. |
| `-h`, `--help` | Show help for the command. |

Global options may appear before or after the command: `va --color=off check hello.va` and `va check
--color off hello.va` are the same. With `-v`, a build prints `Compiling ...`, one per-phase timing
line, and `Finished ... in 0.10s` (the times vary):

```text
timing (ms): manifest 20, load 20 (stdlib 19), parse 8 (stdlib 8), typecheck 8 (stdlib 7), mir 90 (stdlib 89), codegen 15, opt 230, llc 200, link 20, total 620; module loads 4 (stdlib 3)
```

The phases are manifest and import-graph validation, module loading, parsing, typechecking, MIR
lowering with its flow and escape checks, LLVM IR emission, the LLVM optimizer, `llc`, and linking.
Frontend phases accumulate across every module loaded, imports included, and the `(stdlib N)` part
is the share spent on standard library modules rather than your code, so a slow build says where
the time went. `va check -v` prints the same line with the backend phases at zero. With `-q`,
warnings and informational lines are suppressed, which is what scripts want when only the exit code
matters.

## Check, build, run

The three compile commands share one shape:

```sh
va check hello.va
va build hello.va -o hello
va run hello.va
```

`check` type-checks without producing a binary: the fast feedback loop for editors, CI, and agents.
`build` compiles to a native executable. `run` compiles, runs, and exits with the program's own exit
code.

Every compilation also verifies the generated LLVM IR before it becomes machine code. The compiler
scans the IR it emits and rejects constructs VA must never produce, such as `poison`, `undef`,
`unreachable`, integer no-overflow flags, and any fast-math permission that would let the backend
fuse or reassociate floating-point arithmetic. After the LLVM optimizer runs, the optimized IR is
scanned again: floating-point permissions and misplaced `poison` or `unreachable` fail the build,
while refinements the optimizer proved safe pass. A failure here is a compiler bug, and the error
says so. `check` produces no IR, so it skips the scan by default; `VA_VERIFY_UB_FREE=1 va check`
opts into generating each target's IR and scanning it, at the cost of the code generation step.

The entry file is optional. With no entry, the manifest decides: `bin` is the
executable root, `entry` is the importable module, and without either key the
convention entry beside the manifest applies: `main.va`, `lib.va`,
then `index.va`. There is no `src/main.va` or `src/lib.va` default. A package whose entry defines no `main` is library-only.
`va package --json` prints the resolved root, entry, and bin.

### Output naming

The default binary name is never `a.out`. Building a single entry file names the output after the
entry filename stem: `hello.va` builds `hello` on Linux and macOS, `hello.exe` on Windows, and
`hello.wasm` for a wasm target. Building a package names the output after the package. Use `-o` (or
`--output`) to choose the path yourself:

`va build hello.va -o hello` then `./hello` prints `hello 42`.

### Program arguments

Everything after `--` in `va run` is forwarded to the program, untouched by the compiler:

`va run hello.va -- --port 8080` still prints `hello 42`. The `--` separator matters: without it,
`--port` would be read as a compiler option and rejected as unknown.

### Build modes

| Mode | Optimization | Safety checks |
| --- | --- | --- |
| `debug` (default) | light cleanup only | all |
| `release-safe` | yes | all kept, including overflow and bounds |
| `release-fast` | yes, for speed | all kept; `debug_assert` stripped |
| `release-small` | yes, for size | kept |

Select a mode with `--mode` or with the matching flag:

```sh
va build hello.va --mode release-safe -o hello-rs
va build hello.va --release-fast -o hello-rf
```

Build modes never change the meaning of plain integer arithmetic. Overflow
panics in `release-fast` exactly as in debug, including compound assignment
such as `+=` and negation, vector lanes, and integer reductions. Bounds
checks, division and remainder checks, shift counts, and checked casts panic
in every mode too, unless the compiler can prove the check redundant.
Wrapping happens only where the wrapping operators (`+%`, `-%`, `*%`) are
written, and saturating only where `+|`, `-|`, `*|` are written. What
`release-fast` trades is optimization effort, debug information, and
`debug_assert`, which it strips.

The CPU is separate from the mode. Without `--cpu`, code generation targets
the portable baseline for the architecture (SSE2-width vectors on x86_64), so
the binary runs anywhere that architecture runs. `--cpu x86-64-v3` lets the
optimizer plan for AVX2-width vectors, and `--cpu native` for the machine
doing the build:

```sh
va build hello.va --release-fast --cpu x86-64-v3 -o hello-v3
va build hello.va --release-fast --cpu native -o hello-native
```

Both are opt-ins, never the default: a binary built for `x86-64-v3` or
`native` needs a CPU with those features and can crash on older hardware.
`--cpu generic` names the baseline explicitly. An unknown CPU name is a
plain error naming the flag, and `va env --cpu x86-64-v3` shows the
selection. The choice is part of the object cache key, so switching CPUs
never reuses an object built for another one.

Only code reachable from `main`, global initializers, and exported `extern` definitions is
emitted, in every mode: importing a package does not pull its unused functions into your binary
or into the optimizer's workload. Reachability follows direct calls, function values such as
interface (vtable) entries and thread spawn targets, and closures.

Reachability also decides what gets analyzed, not only what gets emitted. Importing a package
costs nothing until you use it: `va build` and `va run` typecheck and lower only the
declarations your program reaches, in your package and in dependencies alike, so a broken
function nobody calls does not block a build. `va check`, `va test`, and `va bench` are the
honest gate for your own code: they analyze every declaration in your package, reached or
not, while dependencies still contribute only what your code reaches. A dependency's broken
unused function is caught by that dependency's own `va check`, and by your build the moment
you call it. `--check-deps` analyzes every declaration in dependencies too, for CI that wants
the old eager behavior. Two consequences are deliberate: a dependency's global initializer
and top-level `comptime` block run only when your code reaches them, and warnings from
unreached dependency code are not reported. Your own global initializers always run, and an
unused import of a missing file is still an error. `va build -v` and `va check -v` report how
many function bodies were reached out of how many were present.

In the release modes the compiler runs the LLVM optimizer over the whole program before code
generation, so small functions are inlined into their callers, parameter slots become registers,
and dead code is removed. Because a build is a whole program, release builds also internalize
everything outside code cannot name: the entry point, `main`, and `pub extern "c"` exports stay
external, while VA, standard library, and runtime functions become internal so unused runtime
code is deleted and calls can be devirtualized. Debug builds keep every symbol. Panics and error unions keep working the same way in every mode; only the speed and size of the
result change. Debug mode runs only light cleanup (parameter slots become registers, obvious
folds) with no inlining, so the code you run maps closely to the code you wrote and backtraces
name every frame, while tight loops do not pay for stack slots. Release backtraces name the
panicking function, every ancestor that can panic in its own body, and `main`; a pure forwarding
frame that only passes a call through may be omitted, because recording every frame would tax
every call. Release binaries also drop the symbol table; panic backtraces are unaffected because
they come from frame names the runtime records, not from symbols, but external debuggers and
profilers see less, so use a debug build for those.

### The object cache

Repeat builds skip the LLVM optimizer and `llc` when nothing that affects the result has changed.
The cache key is the exact LLVM IR the compiler generated, plus the target, build mode, and the
identity of the LLVM tools, so a hit can never serve stale code: any source, standard library,
compiler, or flag change that matters produces different IR or a different key. The frontend
(parsing, typechecking, MIR) reruns every build and regenerates the IR; only the backend steps
are skipped, which `va build -v` shows as `opt 0, llc 0` in the timing line.

Entries live in `$XDG_CACHE_HOME/va`, or `~/.cache/va` when that is unset. Set `VA_CACHE_DIR` to
put them elsewhere, or `VA_NO_CACHE=1` to disable the cache. Deleting the directory is always
safe; it only costs one slower build.

### Targets, freestanding, sanitizers, debug info, libraries

Compile commands accept these options:

| Option | Meaning |
| --- | --- |
| `-t`, `--target <ARCH-OS[-ABI]>` | Target triple. The ABI is the libc opt-in: `gnu`/`musl`/`msvc` auto-link that libc, `none` links no libc. Default resolution is described below. See `va targets`. |
| `--static` | Link libc statically. Only for `gnu`/`musl` targets, which are dynamic by default. Linux `none` is already static. |
| `--freestanding` | Build without a hosted runtime. |
| `--sanitize <address,leak,thread,undefined>` | Enable sanitizer checks. |
| `-g`, `--debug-info` | Emit debug info for `gdb` and `lldb`. |
| `-l <LIB>` | Link against a library. Repeatable. |
| `-W<WARN>` | Warning policy, for example `-Werror` or `-Wno-unused`. |
| `--error-limit <N>` | Stop after N errors. Default 20, `0` means all. |
| `--check-deps` | Analyze every declaration in dependencies, not only reached ones. |

```sh
va build hello.va -t x86_64-linux -o hello-t
va build hello.va -g -o hello-g
va build hello.va --sanitize address -o hello-san
va build hello.va -l m -o hello-lm
va build hello.va -t x86_64-linux-gnu -o hello-gnu
va build hello.va -t x86_64-linux-musl --static -o hello-musl
va check -Werror unimp.va
va check -Wno-unused unimp.va
```

An invalid target or mode value is a usage error, exit code 2, with the expected form spelled out:

For example: ``error: invalid --target value `bogus-triple`: expected <arch>-<os> or <arch>-<os>-<abi>, for example x86_64-linux, x86_64-linux-gnu, or wasm32-wasi. Run `va targets` to list them``, followed by a `Try `va help`` line.

Cross-compiling works for the listed triples (building for `aarch64-linux` on x86_64 produces an ARM
executable). VA ships no debugger: `-g` emits DWARF and you use `gdb` or `lldb`.

## Dump and lex: looking inside the compiler

`va dump` is the one mechanism for compiler output other than the executable. It prints an
intermediate representation to stdout, or to a file with `-o`:

```sh
va dump tiny.va
va dump --mir tiny.va
va dump --llvm tiny.va
va dump --asm tiny.va
va dump --mir -o tiny.mir tiny.va
va dump --builtin
```

`--llvm-ir` is an alias for `--llvm`. `--builtin` prints the
generated `builtin` target facts for the selected target and mode
(chapter 13) and needs no entry file.

MIR is the default. For this program:

```va
fn add(a: i32, b: i32): i32 {
    return a + b
}

fn main(): i32 {
    return add(1, 2) - 3
}
```

`va dump tiny.va` prints:

```text
fn add(%v0: i32, %v1: i32): i32 {
bb0 entry(%v0: i32, %v1: i32):
  alloca %a.0: i32
  store %a.0, %v0
  alloca %b.1: i32
  store %b.1, %v1
  %v2: i32 = load %a.0
  %v3: i32 = load %b.1
  %v4: i32 = add.checked %v2, %v3
  return %v4
}
```

(The `main` function follows in the same form.) Note `add.checked`: in debug mode, arithmetic
carries its overflow check in the IR, where you can see it. `--llvm` prints LLVM IR (starting with a
`; VA module` comment and the target triple), and `--asm` prints target assembly. Choose only one of
the three; asking for two is a usage error:

The error is ``error: choose only one of --mir, --llvm, --asm, or --builtin for `va dump` ``, followed by a `Try `va help`` line, and the exit code is 2.

There are no `--emit-*` build flags. Using one is an error, and the common spellings point at the
`va dump` equivalent:

```sh
va build --emit-llvm-ir hello.va
va build --emit-asm hello.va
```

```text
error: unknown option --emit-llvm-ir for `va build`. Use `va dump --llvm` instead
Try `va help` for the list of commands.
error: unknown option --emit-asm for `va build`. Use `va dump --asm` instead
Try `va help` for the list of commands.
```

`va lex FILE` prints the token stream, one token per line, with byte offsets. It exists for compiler
debugging and editor tooling:

```sh
va lex tiny.va
```

The output starts `fn("fn") f0:0..2`, `ident("add") f0:3..6`, and continues in that form, ending
with an `eof` token. Newlines are tokens too, because statements end at newlines.

## Format, check, lint, fix

One path rule serves `va fmt` and `va check`. Both take zero or more paths. With no path, or with
`.` inside a package, they select the current package, found by walking up to `va.toml`. An explicit
file is selected as itself, even a hidden or ignored one. An explicit directory contributes the
`.va` files under it, skipping hidden entries, `.git`, build output, gitignored files, symlinked
directories, and nested package roots; naming a nested package directory selects that package under
its own config. Several paths union and deduplicate, so `va fmt . src/a.va src/` processes each
file once. A `[files]` section in `va.toml` narrows package selection with `include` and `exclude`
globs; naming a file explicitly always overrides it. With no package and no path, both commands
exit 2 and name the fix.

The formatter is canonical and non-configurable, in the `gofmt` model: 4-space indentation, one
statement per line, no alignment of consecutive declarations. If you and the formatter disagree, the
formatter wins. Formatting is a physical file operation: `va fmt` never follows imports. Blank
lines that separate doc blocks, attributes, and declarations are preserved (several collapse to
one), so a module doc at the top of a file, separated from the first declaration by a blank line,
stays a module doc after formatting instead of reattaching to that declaration.

```sh
va fmt
va fmt messy.va
va fmt src --check
va fmt - < messy.va
```

`va fmt -` reads stdin and prints the formatted source to stdout, with diagnostics on stderr.
Batch formatting continues past parse failures, writes the successes, never writes unparseable
source, and ends with a summary (`fmt: 2 formatted, 1 unchanged, 1 parse errors, 0 read errors`).
`--check` writes nothing and exits 1 if anything would change, the CI form. `--error-limit` applies
across the whole invocation, and `--error-limit=0` shows every diagnostic.

`va check` parses, resolves imports, and type-checks. Selected files are analysis roots, and the
dependency graph they reach is checked with them, so cross-module findings are reported, not
silently missed. Plain `va check` reports mandatory errors and enforced lint families (the `deny`
and `forbid` levels of chapter 15). `va check --lint` additionally reports the syntax, correctness,
and guideline families at their configured levels; naming conventions stay opt-in. Warnings alone
exit 0; `-Werror` makes them exit 1, and `-W<family>` and `-Wno-<family>` override one family for
one run, for example `va check --lint main.va -Wnaming`. Batch checks end with a summary naming
what was passed (`check: package, 1 selected, 3 dependencies, 0 errors, 6 warnings`; `folder`
for a plain directory, `file` when several files are named, or a joined form such as
`file+folder` for mixed paths),
separating selected roots from dependency files, and its error and warning totals count every
diagnostic the run printed, enforced lint findings and manifest warnings included, in color and
JSON output alike. `va check - --stdin-path main.va` checks stdin
source under that file identity, so package context, imports, and diagnostic names work; without
`--stdin-path` it exits 2 naming the flag.

`va check --fix` applies the verified machine fixes some diagnostics carry, such as removing a
redundant cast, an identity operation, a needless `return`, an unnecessary `unsafe`, or an unused
`#[allow(...)]`, and changing a never-changed `var` to `const`. It implies `--lint`, re-checks the
fixed source, and reports what remains; findings with no machine fix applied are named, never
skipped silently. `--dry-run` previews and writes nothing. Formatting whole files stays `va fmt`'s
job: `--fix` does not reformat. `va check --fix va.toml` runs the manifest migration.

Lint does not wait for a clean typecheck. When a file has a type error, an unknown import, or a
broken dependency, `va check --lint` still reports the syntax, correctness, and guideline findings
it can prove, alongside the mandatory error, and plain `va check` still reports enforced families.
`va check --fix` in that state applies the fixes that only depend on syntax and scope, and names
the fixes it withholds because they depend on types that did not check, such as removing a
redundant cast, so you can fix the type error first and run `--fix` again.

Lint coverage is your own package, not just the entry file. `--lint` and `--fix` report findings in
every selected package or folder file and in own-package files reached through imports, including a
helper nobody imports yet, and `--fix` writes each fix to the file it belongs to. Dependency and
standard library files are not linted by your check; they answer to their own package's check.
Plain `va check` keeps its narrower surface: the entry, its import graph, mandatory errors, and
enforced families.

The editor and the CLI agree for the same file under the same selection. An open file in the
editor is linted as itself, exactly like naming it explicitly: `va check --lint path/to/file.va`
reports the same findings the editor shows for that file, and naming its folder reports them too.
A package check is a different selection: it covers the selected package's files, so a file that
belongs to no package, such as a sample under `editors/`, is not swept into some other package's
check just because it is open in the editor. Name the file or its folder to check it from the CLI.

There are no `va lint` or `va fix` commands. Typing either is an unknown-command error that points
at `va check --lint`, `va check --fix`, and `va fmt`.

## Test and bench blocks

Tests live in the source, next to the code. A `test "name" { ... }` block at item position is
collected by `va test`. No imports, no framework, no attribute. A test fails by panicking.
Benchmarks are `bench "name" { ... }` blocks run by `va bench`:

```va
fn add(a: i32, b: i32): i32 {
    return a + b
}

fn main(): i32 {
    return add(1, 2) - 3
}

test "addition works" {
    if add(1, 1) != 2 {
        panic("math is broken")
    }
}

test "addition with zero" {
    if add(5, 0) != 5 {
        panic("zero broke it")
    }
}

bench "add" {
    const x = add(1, 2)
    _ = x
}
```

```text
$ va test calc.va
ok addition works
ok addition with zero
2 passed, 0 failed
```

```text
$ va bench calc.va
bench add: 0.000 ms/iter (1000 iters)
1 passed, 0 failed
```

Status note on testing completeness. `va test` runs the `test`
blocks in the entry file and its imports; there is no separate
test-file discovery, no setup or teardown, and no assertion
library beyond `assert(condition, "message")` and `panic`. The
`testing` package today is one helper, a failing allocator for
allocation-failure tests. The compiler's own coverage is mostly
inline snapshot tests and end-to-end cram suites; its dedicated
unit-test directory is still empty, so do not read a green
`va test` as proof that every layer is unit tested.

The bench timing is a sample; your number will differ. Contributors measuring the compiler and
standard library themselves use the suite in the repository's `bench/` directory
(`python3 bench/run.py`, documented in `bench/README.md`): runtime, compile-time, I/O, and editor
diagnostics benchmarks against C baselines, run sequentially with medians. It is not part of the
test suite, because a full run takes minutes. `--filter TEXT` runs only tests or benches whose name contains the text:

```text
$ va test calc.va --filter zero
ok addition with zero
1 passed, 0 failed
```

A filter that matches nothing prints `0 tests` and exits 0. A failing test reports the panic exit
code and the command exits 1:

```text
FAIL this fails (exit 101)
0 passed, 1 failed
```

The panic message and backtrace go to stderr (chapter 15). For machines, `--message-format=json` (or `--json`) emits one JSON object per test, then a summary
object:

```text
$ va test --message-format=json calc.va
{"name":"addition works","status":"passed","duration_ms":0.437}
{"name":"addition with zero","status":"passed","duration_ms":0.475}
{"passed":2,"failed":0}
```

Durations vary per run. `va bench --message-format=json` currently prints the human bench line
followed by the JSON summary object, so parse bench JSON with that in mind.

## Documentation, explain, language server

`va doc FILE` generates API documentation from `///` doc comments. The default output is a single
HTML page on stdout:

```text
$ va doc documented.va
<!DOCTYPE html><html><body>
<h2>fn add</h2><p>/// Adds two numbers.</p>
<h2>struct Point</h2><p>/// A point in 2D.</p>
<h2>fn main</h2><p></p>
</body></html>
```

With `--message-format=json` you get one JSON array of objects with `name`, `kind`, and `doc`
fields:

```text
[{"name":"add","kind":"fn","doc":"/// Adds two numbers."},{"name":"Point","kind":"struct","doc":"/// A point in 2D."},{"name":"main","kind":"fn","doc":""}]
```

Status note: doc generation is minimal today. It lists declarations (including non-`pub` ones),
keeps the `///` marker in the doc text, and does not yet render signatures or cross-references.

`va explain CODE` prints the long explanation of a diagnostic code, offline, from the binary's own
registry:

```text
$ va explain E0307
E0307
E0307: You cannot assign to this. Only `var` bindings, fields of mutable values, and elements of mutable slices can be assigned to.
```

Chapter 15 covers diagnostics in full. An unknown code exits 1 and suggests the nearest known code
when there is one.

`va lsp` runs the language server over stdio; editors launch it, you rarely run it by hand. It
speaks standard LSP (UTF-16 positions, incremental document sync) and advertises diagnostics,
formatting, hover, go-to-definition, go-to-type-definition, find references, rename with prepare
rename, completion, signature help, document and workspace symbols, document highlight, folding
ranges, selection ranges, semantic tokens, inlay hints, code actions (quick fixes, refactors, and
source actions), call hierarchy, go to declaration and implementation, document links, and code
lenses. Point your editor's LSP client at `va lsp`.

Editor diagnostics come from the same module loading as `va check`: relative imports, manifest
dependencies, and real standard library sources are loaded transitively, so a member expression
that the compiler resolves does not report a missing member in the editor, at any depth.
Reachability matches `va check` too: every declaration in your own package is analyzed, while a
dependency, the standard library included, is analyzed only as your code reaches it. Opening a
file that calls `math.sqrt` does not typecheck the whole math package, and a broken declaration
in a dependency that nothing reaches is reported when you open that dependency file or run
`va check --check-deps`, not on every importer. If a reached dependency declaration is broken,
the importing file shows one diagnostic on the import naming the
cause, rather than a cascade of missing-member errors, and fixing the dependency clears the
importer without touching it. Open buffers win over disk, so diagnostics can differ from
`va check` until you save. The open file's `test` and `bench` bodies are checked too, as
`va test` would check them, even though `va check` prunes them: an error inside a test is
reported where you are writing it, not left for the next test run. Warning policy flags and
manifest or lockfile validation remain `va check` concerns. Findings whose span is dead weight
(unused declarations, dead stores, redundant casts, unreachable code and arms, self-assignments)
are greyed out in the editor, and deprecated declarations and the legacy method form are struck
through, so the code the warning is about reads as already on its way out. Published
diagnostics carry the document version they were computed from, so an editor can drop a
stale publish that a newer edit has superseded instead of clearing fresh squiggles with it.
An unknown member is an error in both places with the same code and span: `content.as_str()`
on a `collections.List(u8)` reports `E0203: type collections.List(u8) has no field as_str`
in the editor exactly as `va check` prints it, annotated, inferred, or alias-constructed.

Completion is more than a word list. After a dot it offers the members of an imported module and
the fields, methods, and variants of the receiver's type, including when that type is only
inferred: a copy of another value, a call or index result, a for-loop or destructured variable,
an anonymous record, a chained field, or a generic instantiation such as `collections.List(i32)`,
whose method signatures show the substituted type arguments. A `str`, slice, or array receiver
offers `len`; an optional or error-union receiver offers nothing, because VA rejects member access
on both, so unwrap with `.?` or `?` first and complete on the result. Only members the compiler
accepts are offered: a value offers fields, variants, and instance methods, associated
definitions such as `time.Duration.from_seconds` complete after the type name instead, plain
backdrop-first functions such as `fs.read(bd, file, buf)` are module members and never complete
after a file value, and unmarked fields complete only inside their own package. A leading dot offers
shorthand members from the expected type (a binding annotation, a return type, an assignment
target, an argument's parameter type, a record field type, or an error union's error enum):
variants for an enum, type methods for a struct, so `var p: Point = .` offers `make` and
reassignment `p = .` offers it too, whether `p` was annotated or inferred. With no expected
type it offers nothing, because the shorthand is invalid there and the editor does not guess
a type for you. Fields and instance methods are not offered, since shorthand cannot
construct them. A
payload constructor inserts its field names with a tab stop per value, as in
`Circle(radius: $1)`. Inside a switch, arm completion offers the variants no case covers yet, in
qualified form, because VA patterns do not parse shorthand. Named argument names, payload and
record field names, attributes inside `#[...]`, and types in type position complete in place, and
`enum(error)` is a keyword item alongside `enum`. Public members of standard library packages and
workspace modules you have not imported appear by their plain name; choosing one inserts the
qualified name and adds the import binding, and a module already imported under another alias is
offered qualified under that alias instead of being imported twice. Inside `@import("...")`
completion offers standard library package names, dependency and
`[alias]` names from the file's own `va.toml`, and the files and
folders relative to the importing file. Folders end in `/` and
drill in as you type, so `@import("src/he` and `@import("./` keep
completing at every path segment, and a dependency or alias name
followed by `/` completes inside that package. Path completion
stays inside import strings: an ordinary string literal gets no
path suggestions. Typing `@` offers every
intrinsic with its signature, a plain explanation, and a note where an `unsafe` block is required;
hover and signature help cover intrinsics too. Keywords complete as snippets with tab stops. The
initial completion list stays lean, with a label, kind, and signature per item; highlighting an
item resolves its documentation, the same hover form and doc comment hover shows. Ctrl-click (or
go-to-definition) follows imports into the defining file, including standard library members such
as `fmt.println`. For an import binding the three clicks differ: the binding at a use goes to its
`const h = @import("helpers")` line, the import string goes to the module file itself, and a
member goes to that member's definition. Hovering an aliased import identifies it, naming the
target and its `[alias]` declaration in `va.toml` above the member list, while the inlay hint
stays plain `: module`. Import completion marks alias names with their target, as in
`alias of backdrop`. Hover shows the signature
and doc comment from the definition. Intrinsics are the exception: they have no source definition,
so ctrl-click on one does nothing and hover is the documentation. The panic family is the same:
`assert`, `debug_assert`, and `panic` need no import and have no declaration to jump to, so hover
shows the signature, as in `fn assert(cond: bool, msg: str): void`, completion offers them with
call snippets, and signature help and parameter-name hints work at their call sites. Hovering
`unreachable` shows `unreachable: never`. A declaration of your own with one of these names
shadows the builtin, and hover and ctrl-click go to your declaration instead.

Enums and error enums get the same treatment as functions. Hovering a variant, whether at
its declaration, a qualified use such as `Color.Green`, a shorthand use such as `.Green`, a
switch pattern, or a payload constructor such as `Shape.Circle(radius: 1.0)`, shows one terse
line in binding style plus the value VA assigns: `Green: Color = 5` for a unit variant,
`Circle(radius: f64): Shape = 0` for a payload variant, `Empty: ParseError = 0` for an error
member, with the doc comment below when there is one and nothing else. Values count from 0 in
declaration order, and count on from a written value such as `Green = 5`, so the next variant
is 6. Hovering the enum itself shows `enum Color`, or `enum(error) ParseError` for an error
enum, with its backing type when one is written, as in `enum Backed : u8`, plus its doc
comment. Field hover is the same terse style: `radius: f64` and the doc comment. Signature help covers payload constructors, shorthand included, and the
highlighted field follows the name you wrote, since named fields may be written in any
order. Document symbols nest variants under their enum, and workspace symbol search finds a
variant by name with its enum as the container. Go to type definition from a variant lands
on its enum. A shorthand variant resolves from the expected type a binding annotation,
return type, assignment target, argument parameter, record field, or comparison supplies.
Where none of those names an enum it is left unresolved rather than guessed, matching the
compiler, which rejects shorthand with no expected type. The same expected-type resolution
covers shorthand type methods: hover, definition, signature help, and parameter hints on
`.make(1, 2)` in a `Point` position, reassignment included, land on `Point.make`.

Doc comments show on structs the same way: hovering a struct at its declaration, a type
annotation, or a literal shows the shape (fields with visibility and types) with the doc
comment below it, and highlighting the struct in completion resolves the same documentation.
Field hover shows `x: i32` and the field's doc comment, at the declaration, in a literal, and
at an access such as `p.x`, imported structs included. Signature help covers struct literals
too: inside `Point { x: 1, y: }` it shows `Point { x: i32, y: i32 }`, the struct doc comment,
and each field's doc comment on its parameter, with the highlighted field following the name
you wrote. A doc comment on an enum payload field (`radius: f64` inside
`Circle(radius: f64)`) shows the same way. Doc markdown survives rendering: a blank `///`
line is a paragraph break, list items keep their markers, and a `/** ... */` block doc loses
only its markers and leading `*` alignment. A doc block at the very top of a file, separated
from the first declaration by a blank line, documents the module: hovering an import of that
file shows it above the member list, and it no longer attaches to the first declaration in
the file. A doc block touching a declaration, or followed by that declaration's own doc
block, belongs to the declaration as before.

Rename and references search the whole workspace, including files that are not open: the
workspace folders, the package containing the file (found through its `va.toml`, including path
dependencies), and open buffers, which win over the text on disk. An importer is covered under
whatever alias it chose, and a name reached through a re-export counts too. Record literal and
pattern field names, named arguments, and named format placeholders such as `"{total}"` are
occurrences, and renaming a field or a local that appears as record shorthand (`Point { x }`)
expands the shorthand so the other side keeps its name. Every candidate is checked against the
declaration before it counts, so a shadowed binding, a same-named field of another struct, and
text inside strings and comments never match. The search skips build output, version control
and hidden directories, and ignored paths, and a use the server cannot resolve is left alone
rather than guessed at. Renaming standard library members is refused, and so is a new name the
parser would not accept as an identifier, such as a keyword.

Rename covers every declaration kind: locals, parameters (named arguments at call sites
included), functions and methods, structs, enums and their variants, fields, type aliases,
import bindings, and generic type parameters, including the owner spelling in
`fn List(T: type).get(self: *List(T))`, where renaming the binder `T` from any of its occurrences
rewrites the binder and its uses in that one definition only, never another method's binder or the type function's parameter. An `[alias]` key in `va.toml` renames the same way: F2 on the key, or on
the alias head inside an `@import("utils")` string, rewrites the key, any chained alias target
naming it, and the head of every import literal in the declaring package, open files or not. A
nested package with its own `[alias]` of the same name is a different alias and is left alone,
and an alias cannot be renamed to a standard library name or to a name the manifest already
declares. Renaming a `.va` file in the explorer asks the server first: relative import strings
that named the file are respelled from each importing file, and `[alias]` targets and
`entry`/`bin` values naming it are respelled in their manifest, each in the style it was
written (a `./` prefix, a `.va` suffix, and a folder spelling of an `index.va` all survive).
Imports through an alias or dependency name need no edit, because the declaration they resolve
through is what changed. F2 on a relative import string itself does nothing: rename the file
instead. Folder renames are not covered yet.

Inferred types are visible without writing them. An unannotated `var`, `const`, or
`comptime const` declaration, a destructuring binding, a switch payload binding such as the
`radius` in `case Shape.Circle => |radius|`, and a for-loop variable show the type
the typechecker inferred as an inlay hint next to the name, and hover, completion, and symbols
carry the same resolved type, so `const scores = [10, 20, 12]` reads as `[3]i32` everywhere.
Array lengths render when known, including a length written as a `comptime const`, and generic
types render in source form such as `collections.List(i32)`, and tuple types render as written,
so `const pair = backdrop.with_cancel(alloc)?` reads as `[backdrop.OwnedBackdrop, backdrop.CancelSource]`
in hover, hints, completion, and symbols. Hovering a tuple index shows the member type, as in
`pair.1: backdrop.CancelSource`, index and slice expressions hover the same way, and completion
after a tuple receiver offers its indices with their types. A type-value binding spells the type
it names, `const Ints = collections.List(i32)`, and a union switch payload binding shows the case
type, `ok: i32` or `err: ParseError`. Inside a generic function or method, hints name the
type parameter itself: in `fn process(T: type, value: T)`, `const copy = value` reads
`copy: T` and `var items = collections.FixedList(T).on_buf(buf)` reads
`items: collections.FixedList(T)`, whether or not any call in the file instantiates `process`
yet, and instantiating it with several types does not stack several hints on one binding.
A generic function or method with no written return type shows the inferred one the same
way, as in `fn wrap_id(T: type, value: T): T` rendered by the editor. Hovering a struct shows its shape, fields with visibility
and types, and hovering an enum or error enum lists its variants with payloads; a shape longer
than 12 fields or variants truncates with a count of the rest. An import binding shows a
`: module` inlay hint, and hovering it lists the module's public members. Annotated declarations get no
hint, since the type is already written. The types come from the compiler rather than from
guessing at initializers, and that stays true in a file with a type error: the server recovers
the types it can still prove, so an error in one function keeps the hints and hover types in
the others, a broken switch arm keeps the other arms' payload hints, and an error-union binding
keeps its type. Anything that depended on the error shows no type rather than a guessed one,
including a binding initialized from a broken one and a return type inferred from a broken body.
Recovery works at statement granularity, so a broken switch scrutinee or loop iterable loses
that construct's payload and loop-variable hints while other declarations keep theirs. The VS
Code client controls hints with `va.inlayHints.enabled`, on by default.

Call arguments show the parameter name before each value, so `clamp(15, 0, 10)` reads as
`clamp(value: 15, lo: 0, hi: 10)` with the names rendered by the editor, and a function or
closure with no written return type shows the inferred one after its parameter list. Hints
stay quiet where they would only repeat the code: named arguments, an argument that already
spells the parameter name, method receivers, type arguments, the `fmt` template argument,
and an inferred `void` return get no hint. Rest arguments are labelled once, where the
trailing values start being collected: `total(100, 1, 2, 3)` reads as
`total(base: 100, ...xs: 1, 2, 3)`, with later elements unlabelled rather than repeating
the name on every value. A spread argument fills the whole rest parameter, so it reads
`total(base: 100, xs: ...ys)`, unless the spread already spells the parameter name. The
bare `...` on an `extern` declaration has no name to show, so its extra arguments stay
unlabelled. Ordinary parameters, rest parameters included, require a written type, so
there is nothing to infer on the declaration side except destructuring parameter names,
which do show their type, and hover shows a rest parameter with its element type, as in
`...xs: i32`. The call-site names have their own switch, `va.inlayHints.parameterNames`,
on by default. Hover is the signature and the doc comment, nothing more.

Intrinsics show complete typed signatures in hover, completion, and signature help, since they have no source declaration to jump to: `@offset_of(T: type, field: name): usize`, `@clz(x: T): T`, `@variant_of(value: enum): str`. A cast target that comes from the expected type is named `T` in the signature, with a note saying where `T` comes from. Intrinsic arguments get parameter-name inlay hints like function calls, so `@rotate_left(value, 3)` reads with `x:` and `n:` rendered by the editor, and `@offset_of(Point, y)` reads with `T:` and `field:`. An argument that already spells the parameter name gets no hint, and `@import` gets none either, since its string literal path needs no label.

Code actions are the lightbulb fixes, the refactor menu, and the source action menu. A quick fix appears only where the diagnostic has one honest mechanical fix: remove an unused import or function, rename an unused constant or parameter with a leading underscore, correct a name, module member, field, variant, or type to the one near candidate, import the module that exports a missing name, add a missing module import, add the missing switch arms for an enum, error enum, or error union (payload bindings included, with an `unreachable` placeholder body that typechecks and says the arm is not written yet), add a placeholder `return unreachable`, remove a duplicate switch arm, remove a statement after a diverging one, remove a self-assignment, remove a dead assignment whose value is a literal or a plain read (never one whose value comes from a call), or remove a switch arm an earlier arm already covers. An optional switch gets an `else` arm for the null case, because `case null` does not parse in VA today. Refactors write the inferred type in as an annotation or return type, take a redundant annotation out only when the type stays the same without it, extract a selected expression into a `const` before its statement, and inline a single-use pure binding; each refactor is checked against the compiler on a copy of the file before it is offered, so an edit that would change a type is never shown. Source actions fix all safe problems (removing unused imports), format the document, and organize imports. There is no extract function yet: the editor cannot yet prove free-variable types, mutation, and control flow for a top-level function, so it does not guess.

Navigation goes further than ctrl-click. Call hierarchy (Show Call Hierarchy in VS Code) lists
incoming callers across the workspace, including files that are not open, verified against the
declaration the same way references are, and outgoing callees from the body: imported and standard
library functions, methods, generic templates, payload variant constructors such as
`Shape.Circle(radius: 1.0)`, and closure bindings. Recursion and mutual recursion are ordinary
edges, and a call inside a named closure belongs to that closure. Intrinsics and compiler-provided
members such as `fmt.println` have no source declaration, so they get no item rather than a fake
one, and a call through a value the server cannot resolve, such as a callback parameter, is left
out. Go to declaration follows an alias to the original: a type alias to the type it names, a
binding that aliases a function to that function, and an import alias or re-export to the imported
file. VA has no interfaces, so go to implementation covers the shapes that exist instead: a type
alias to its concrete type, an enum to its variants and a variant or error member back to its
enum, a generic or type-function instantiation such as `collections.List(i32)` to its template,
and a vtable-shaped struct such as `io.Writer` or `mem.Allocator` to the functions in the
workspace and its own file that produce a value of it. An ordinary function or struct returns
nothing there. Document links make `@import` paths clickable, relative files, standard library
packages, and manifest dependencies alike, along with dotted names in backticks in doc comments
that resolve, such as `` `collections.List` ``, and URLs in comments; a broken import gets no
link. In highlighting, the `error` in `enum(error) IoError` is a qualifier like `pub` or
`comptime`, colored distinctly from the `enum` keyword and from the type name in the
built-in themes (blue, purple, and teal in Dark+), as are the other declaration
qualifiers.

Code lenses sit above declarations in the editor. `Run` above `fn main` runs that file,
saving it first when it has unsaved changes. `Run test` and `Run bench` above test and bench
blocks run that block through the name filter described earlier: `--filter` matches a
substring of the name or a tag, so when a filter would also pull in other blocks the lens
says how many it runs, such as `Run 2 tests matching "addition works"`, rather than claiming
to run one, and a block the runner cannot see gets no lens. Functions, structs, enums, error
enums, variants, error members, type aliases, and constants show a reference count from the
same verified workspace search as find references, with the declaration itself not counted;
the count is computed when the lens is shown, not by scanning the workspace when the file
opens, and clicking it opens the references view. `main` gets Run and no count, and fields,
locals, and parameters get no lens. The VS Code client controls lenses with
`va.codeLens.enabled`, `va.codeLens.run`, `va.codeLens.test`, and `va.codeLens.references`,
all on by default and applied immediately, and VS Code's own `editor.codeLens` setting
applies on top.

Formatting works on a selection and as you type, within honest limits. The formatter itself is
whole-file only, so Format Selection formats the whole document and applies the one changed
region when it intersects your selection: the result is exactly what formatting the file would
produce, the edit stays inside the lines that actually changed (which can extend past a small
selection when one changed region spans it), and a selection with no changes inside it is left
alone. On-type formatting covers two triggers: Enter indents the new line to the bracket depth
there, one extra level for a `case ... =>` arm body and one less when the line starts with a
closing bracket, and Enter between a brace pair opens the middle line; typing `}` at the start
of a line dedents it. It does nothing inside a block comment, and it does not try to reflow
continuation lines the way the full formatter would. Semantic tokens answer full, delta, and
visible-range requests, so highlighting a large file does not resend every token on each edit;
constants, import aliases, and enum variants carry the readonly modifier, and standard library
members carry defaultLibrary. Document sync is incremental: the editor sends range edits, which
the server applies in order, so a keystroke no longer resends the file. The server also watches
the workspace through the client: editing a dependency in another tool, or deleting or creating
one, republishes the diagnostics of open files that import it, and a `va.toml` or `va.lock`
change republishes everything and asks the editor to refresh highlighting, inlay hints, and code
lenses, since resolution itself may have moved. Diagnostics stay push-only: the server publishes
them on open, edit, save, and watched-file changes, and deliberately offers no pull diagnostics,
because an editor that also pulled would show every diagnostic twice.

### VS Code extension

The repository ships a reference VS Code extension in `editors/vscode/`. It provides syntax
highlighting, snippets, build, run, check, test, and bench commands and tasks with a problem matcher that
turns compiler diagnostics into editor problems, and a client for `va lsp`. It finds the `va`
binary from the `va.server.path` setting, else a build at `_build/default/src/main.exe` in a
workspace folder or any folder above it (so opening the VA repository, or a subfolder of it, just
works), else `va` on your `PATH`. The packaged extension does not bundle a server: after pulling
VA, rebuild with `dune build` so the binary matches, or the extension warns that the server is
stale. The status bar shows the server state and its tooltip names the binary in use; the VA
output channel logs discovery and capabilities. Settings cover the server path and arguments,
tracing, format on save, check on save, semantic highlighting, inlay hints, and code lenses. If
the binary is older than the extension, the warning names only the features its missing
capabilities actually gate, down to sub-capabilities such as completion resolve and the code
action kinds, and says what still works.

Opening `va.toml` gives manifest intellisense automatically, with no
schema declaration to write: section and key completion with
documentation, enum and target-triple values, path completion in
path-typed values (`entry`, `bin`, a dependency `path`, and
`[alias]` targets, which also offer standard library names),
hover, symbols, go to definition into dependency packages, and
quick fixes. Path values complete files and folders relative to
the manifest and drill into folders as you type; values that are
not paths, such as a dependency `version` or `[link]` `libs`
library names, get no path suggestions. Hover and completion documentation show a concrete
example under the description of every section and key. The schema
is data in the compiler, shared by the manifest resolver and the
language server, so completion and diagnostics cannot drift from
what the compiler accepts; chapter 10 covers the manifest itself.
Only files named `va.toml` are claimed, in the client selector and
again in the server: other TOML files get no VA diagnostics,
completion, or symbols and stay with your TOML extension, and a
`va.toml` buffer never gets VA language suggestions. There is no
manifest formatter, because reformatting would destroy comments and
layout choices.

One server process serves the whole window, including every folder of a multi-root workspace.
The client sends all workspace folders at startup and forwards folder additions and removals as
they happen; the server resolves standard library sources against every root and republishes
open documents when the roots change, so adding the VA repository folder to an open window fixes
standard library resolution without a restart. The server binary comes from the first folder's
setting and discovery, while build, run, check, test, and bench tasks resolve the binary for the
folder the file belongs to, and the task picker offers a task set per folder. A separate
language server binary per folder is not supported; when folders resolve different binaries, the
output channel says which one the window server uses. There is no debugger integration and no
Test Explorer integration: test and bench blocks run through tasks and code lenses, and debugging
is `va build -g` plus `gdb` or `lldb`.

No prebuilt `.vsix` is committed in the repository. Package it
yourself (below), then install the result with
`code --install-extension va-lang-0.1.1.vsix` and reload the
window. The extension version is `0.1.1`; it is not bumped on
every fix, so a rebuilt package keeps the same filename. To
package it, from `editors/vscode/`:

```sh
npm install
npm run compile
npx --yes @vscode/vsce package
```

Status note: the extension is not on the marketplace yet, and its publisher id is a placeholder.
The `.vsix` install above is the supported route today.

### Tree-sitter grammar for other editors

Editors that use tree-sitter for highlighting, folding, and structural selection get the official
grammar in `editors/tree-sitter-va/`. It is a separate package, `tree-sitter-va`, versioned on its
own under SemVer and licensed under MIT, so any editor can bundle it. The grammar is maintained
from the same normative grammar the compiler parser follows, and its queries cover highlighting,
locals, folds, indentation, textobjects, and Markdown injection in doc comments. Highlighting
matches the VS Code extension where it counts: in `enum(error) IoError` the `enum` keyword, the
`error` modifier, and the type name are three separate captures, variants and error members read
as constructors, and intrinsics such as `@size_of` are distinct from ordinary calls.

The generated parser is not committed, because it is large and changes wholesale on every grammar
edit. Regenerate it after cloning:

```sh
cd editors/tree-sitter-va
npm install
npm run generate
npm test
```

Most editors that build grammars from source run that generate step for you. Tree-sitter is only
the highlighting layer: diagnostics, hover, and navigation in any editor still come from pointing
its LSP client at `va lsp`, which reuses the compiler frontend, so what the editor reports matches
`va check` exactly.

### Highlighting on GitHub

GitHub highlights code through Linguist, and VA is not in Linguist yet, so `.va` files and `va`
code fences on GitHub render as plain text for now. Linguist adds a language only after its
extension has wide real-world usage on GitHub (at least 2000 files in the last year, excluding
forks, spread across many repositories, with the language owner's own repositories filtered
out), which VA does not have yet. The submission package is prepared in
`editors/github-linguist/`: the standalone TextMate grammar, real standard library samples, and
the checklist with the exact language entry and current usage numbers. There is no honest
`.gitattributes` shortcut in the meantime; naming a language Linguist does not know does
nothing, and mapping `.va` to a similar language would misclassify the files.

## Packages, briefly

Package commands are covered in chapter 10. The short version:

`va new myapp`, `va init`, `va add mylib ../mylib`, `va remove mylib`,
`va update`, `va publish --dry-run`.

`va new NAME` creates a package directory with `va.toml`, a `main.va` entry
beside it, and an empty `src/`. `va init [NAME]` does the same in the current
directory, preserving an entry that already exists. `va add` records a path dependency in `va.toml` and locks it in
`va.lock`; `va update` re-resolves and re-locks; `va remove` drops a dependency. `va publish`
publishes to a registry directory, with `--dry-run` to preview and `--registry DIR` to choose where.

## Environment, targets, version, completions

`va version`, `va -V`, and `va --version` all print `va 0.1.0`.

`va env` shows where the compiler thinks things live:

```text
version: 0.1.0
lib: /path/to/va/lib/va
std: /path/to/va/lib/va/std
cache: /home/you/.cache/va
target: x86_64-linux-none
arch: x86_64 (from host default)
os: linux (from host default)
abi: none (from host default (no libc unless opted in))
optimize: debug
linkage: static, no libc, direct syscalls
libc: not linked
```

Your paths will differ. This is the first thing to paste into a bug report.
The target lines show the resolved triple and where each part came
from. Resolution order: `--target` with an explicit ABI wins; a
`--target` without an ABI takes the manifest ABI when the manifest
default is for the same OS, else the OS default `none`; with no flag,
the manifest `[targets] default` in `va.toml` (a full triple, ABI
included); with no manifest default, the host with ABI `none`.

`va targets` lists supported targets, one per line, each with its
ABI and optimize value, for example
`x86_64-linux-none (abi: none, optimize: debug)`. The list is the
full cross product the compiler accepts: `x86_64`, `aarch64`,
`riscv64`, `x86`, `arm`, and `wasm32` across `linux`, `macos`,
`windows`, `freebsd`, `wasi`, and `freestanding`, with the ABIs
that apply to each. Listing a target means the compiler accepts
the triple; it does not mean linking or running there is verified
(chapter 13). `va targets --mode release-fast` shows that mode in
each line. Pass a triple to `-t` to cross-compile.

`va completions` prints shell completions for `bash`, `zsh`, or `fish`:

For example `va completions bash > ~/.local/share/bash-completion/completions/va`,
or `va completions zsh` / `va completions fish` to stdout.

Any other shell name is a usage error naming the three supported shells.

## Color and NO_COLOR

Color is automatic by default: on for terminals, off for pipes. Force it either way with `--color`:

`va check --color=always unimp.va` forces color on;
`va check --color=off unimp.va` forces it off.

`--color=on` is accepted as a synonym for `always`, and `--color=off` for `never`. A non-empty
`NO_COLOR` environment variable disables color when no explicit `--color` flag is given:

For example `NO_COLOR=1 va check hello.va`.

Diagnostics never depend on color (chapter 15), and JSON output never contains ANSI escapes.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success. For `va test` and `va bench`, everything passed. |
| 1 | Compile failure, test failure, parse error in a selected file, `fmt --check` would-change, enforced lint finding, or warnings under `-Werror`. |
| 2 | CLI, config, or environment failure: unknown command or option, bad option value, missing explicitly named path, no package found, invalid `va.toml`. |
| 101 | The program panicked. |

`va run` is the exception: it exits with the program's own exit code, so a program returning 42
makes `va run` exit 42, and a panicking program makes it exit 101. A missing explicitly named
path is exit 2 on every command, with the same clean message and no exception text.

## A worked session

From nothing to a tested, formatted, optimized binary:

```sh
va new greeter
cd greeter
```

```text
created package greeter
next: cd greeter && va run
```

Replace `main.va` with:

```va
const fmt = @import("fmt")
const io = @import("io")

fn greet(name: str): void | io.IoError {
    fmt.println("hello {name}", [])?
    return
}

fn main(): void | io.IoError {
    greet("va")?
    return
}

test "greeting target" {
    const name = "va"
    if name.len != 2 {
        panic("name changed")
    }
    _ = name
}
```

Then check, run, test, format, and build:

```sh
va check
va run
va test
va fmt main.va --check
va fmt main.va
va fmt main.va --check
va build --release-fast -o greeter
./greeter
```

```text
hello va
ok greeting target
1 passed, 0 failed
warning: main.va is not formatted
hello va
```

`va check` passed silently, the first `fmt --check` failed (the formatter collapses that single-
statement `if` onto one line), `va fmt` rewrote the file, and everything after passed. Silence plus
exit code 0 is success throughout; that is what makes the commands compose in scripts and CI.
