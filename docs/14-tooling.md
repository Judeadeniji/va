# 14 — Tooling

**Status:** Working draft. Nothing here is ratified.

## Scope

The command-line interface, the built-in test framework, debugger support, the
language server, documentation generation, and the linter. The principle
throughout: one binary, no required plugins.

## CLI

### D-TOO-1 — Commands

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Commands are executable statements that invoke the compiler, test runner, formatter, or other tools. Each command has a distinct name and may accept arguments.

**Amendments.**
1. `va build` compiles the current module to a bytecode file.
2. `va test` runs all tests in the project.
3. `va fmt` formats the current module using the standard formatter.
3. `va run` executes a module as a script.

**Why.** Clear, consistent command names make the toolchain predictable and scriptable.

**Alternatives.** Different command names for each operation, or a single command with subcommands. The current approach is simpler and more discoverable.

```
va                          print help (also va help, va -h, va --help)
va help <command>           per-command help with examples
va new <name>               create a package
va init [name]              initialize a package in this directory
va build [entry]            compile (entry optional: va.toml entry/bin, else main.va beside va.toml)
va run [entry] [-- args...] compile and run, forwarding args after --
va test [--filter TEXT]     build and run tests
va bench [--filter TEXT]    build and run benchmarks
va check [path...]          typecheck only, no codegen; --lint adds lint findings, --fix applies verified fixes
va fmt [path...] [--check]  format or verify formatting; no path selects the current package
va doc [path...]            generate documentation
va add <name> <path>        add a path dependency
va remove <name>            remove a dependency
va update                   update the lockfile
va publish [--dry-run]      publish to a registry
va explain <code>           explain a diagnostic code
va completions <shell>      print bash/zsh/fish completions
va env                      version, lib/std path, cache dir, host target
va targets                  list supported target triples
va version                  print the version
va lsp                      start the language server on stdio
va -V / va --version        print the version
```

Global flags: `-v/--verbose` (progress and timing), `-q/--quiet`
(suppress informational output and warnings), `--color=auto|on|off|always|never` (on = always, off = never),
`--json` (shorthand for `--message-format=json` on check/test/bench/doc/lint),
`--message-format=human|json`.

**Default output name (user ruling 2026-12-29).** The default output
binary is never `a.out`. Building a single entry file names the output
after the entry filename stem plus the target executable extension:
`prog.va` builds to `prog` on Linux and macOS, `prog.exe` on Windows,
and `prog.wasm` for a wasm target. Building a package names the output
after the package name plus the same extension. `-o <file>` (also
`--output <file>`) overrides the default name and path.

Help is grouped by intent (Project, Compile, Source tools, Packages,
Meta). Every command has subcommand help (`va help <command>`,
`va <command> -h`, `va <command> --help`) with grouped options, defaults
marked, examples, supported file types, and exit codes. An unknown
command prints the grouped help, then a one-line error with a
did-you-mean suggestion, and exits 2. Build modes are documented in help
with their safety semantics: `debug` (default, all checks),
`release-safe` (optimized, checks kept), `release-fast` (optimized for
speed, same checks, `debug_assert` stripped; decision 0091),
`release-small` (optimized for size,
checks kept). Dump is the one mechanism for compiler output other than
the executable: `va dump` prints MIR by default (or with `--mir`), LLVM
IR with `--llvm` (alias `--llvm-ir`), and assembly with `--asm`, each
to stdout or to a file with `-o FILE`; choose only one. There are no
`--emit-*` build flags; using one is an error pointing at the `va dump`
equivalent, and documentation is `va doc`. Dump headings go to stderr
and only when color is enabled, so piped stdout stays plain.

**Why.** `check` separate from `build` is what editors and CI need. `explain`
is what makes error codes useful rather than decorative.

**Open sub-questions.** Is `va fmt` part of the compiler binary or a separate
tool? (Proposal: same binary, because it shares the parser and must not drift.)

### D-TOO-2 — Exit codes

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Exit codes are:
- `0` success
- `1` compilation or test failure
- `2` usage error
- `3` internal compiler error (ICE)

**Why.** Consistent exit codes allow CI systems to distinguish between build failures, test failures, and usage errors. Treating all test failures as `1` simplifies CI configuration.

**Alternatives.** Different codes for different failure types (e.g., 2 for test failures) would increase complexity without clear benefit. The current scheme is simple and matches common practice.

## Testing

### D-TOO-3 — Built-in test framework

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).**

```
test "addition works" {
    assert(1 + 1 == 2, "math is broken")
}

test "parse rejects empty input" {
    expect_error(parse(""), .UnexpectedEof)
}
```

`test` is not a keyword (D-SYN-5): a `test "name" { ... }` block is recognized
contextually at item position, so `test` remains usable as an ordinary
identifier. Test blocks are collected per module and run by `va test`. No
imports are needed, no external framework, no `#[test]` attribute. A filter
argument runs a subset by name substring. Tests run in parallel by default with
`--test-threads=1` to serialize.

**Why.** A language that ships without a test story ships with a thousand
incompatible ones. Built-in tests also give the compiler a natural place to
run examples in documentation.

**Open sub-questions.** Do tests get their own allocator and their own
`main`? (Proposal: yes, a generated runner with a per-test arena, so a leaking
test does not poison the next one.)

### D-TOO-4 — Test output

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Human-readable by default with pass/fail per test and a summary;
`--message-format=json` emits one object per test event with name, status,
duration, and failure message.

## Debugging

### D-TOO-5 — Debug info and debuggers

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** DWARF debug info in debug and release-safe builds, consumed by `gdb` and `lldb`. `va run --debug` starts the program under the debugger if one is found. VA does not ship its own debugger.

**Amendments.** Are VA types mapped to DWARF well enough to print a `Bytes` in the debugger? (Accepted: yes for structs and slices, with a pretty-printer script for collections.)

**Why.** Writing a debugger is a multi-year project; DWARF support is a multi-month one and gets every existing tool for free.

## Language server

### D-TOO-6 — LSP scope

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `va lsp` over stdio, supporting in v0: diagnostics,
formatting, hover (type and doc comment), go-to-definition, find references,
and rename. Completion is later.

**Why.** Diagnostics and formatting are 80% of the value and reuse the compiler
directly. Completion requires a partially-invalid-AST story that the compiler does
not have yet.

### D-TOO-7 — Editor support

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** A tree-sitter grammar for syntax highlighting in editors that
use it, plus the LSP for everything semantic. A VS Code extension is the reference client.

## Documentation

### D-TOO-8 — Doc generation

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `///` comments attach to declarations and are extracted by `va doc` into HTML and JSON. Cross-references in doc comments use a backtick-and-name form (`[Vec]`, `[std.fmt.println]`) that the generator resolves and warns about when broken.

**Amendments.** Are code blocks in doc comments compiled and run as tests? (Accepted: yes, opt-in per block, because doc examples that do not compile are worse than no examples.)

## Linter

### D-TOO-9 — Lint rules

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Lint findings run behind `va check --lint` (the separate `va lint` and `va fix` commands were deleted 2026-12-31; fixes are `va check --fix`). The linter runs a fixed set of rules, each with an ID
(`L0001 unused variable`), a default level (allow/warn/deny), and a
configuration override in `va.toml`:

```toml
[lint]
L0001 = "deny"
L0014 = "allow"
```

No custom rules and no plugin API in v0. Autofix (`--fix`) is planned for
rules marked machine-applicable.

**Why.** A linter that can be extended by plugins becomes a second compiler
with a second type checker. A fixed set stays coherent.

**Amendments.** `--check` mode is added for CI; it fails the build if any
rule is violated. `--check` is equivalent to `--dry-run` but fails instead
of reporting.

## Open questions

- **Q-TOO-1** Does `va fmt` need a `--check` mode that fails CI, or is that
  what `--dry-run` is for? (Proposal: `--check`, explicit.)
- **Q-TOO-2** Is there a `va bench` command and a benchmarking harness?
- **Q-TOO-3** Does the test runner support fixtures, setup/teardown, and
  per-test configuration, or is a test just a block of code?
- **Q-TOO-4** Is there a coverage mode (`--coverage`) and how is it
  instrumented?
- **Q-TOO-5** Are there shell completions and a man page, or is `--help`
  enough?

## Cross-references

- Diagnostics format: [15 Diagnostics](15-diagnostics.md).
- Build modes and incremental builds: [12 Compilation](12-compilation.md).
- Package commands and manifest: [08 Modules](08-modules-and-packages.md).
- Doc comment syntax: [01 Syntax](01-syntax-and-grammar.md).
