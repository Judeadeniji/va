# Appendix C: CLI reference

Every command, its usage, its specific options, and its exit codes, taken
from `va help <command>` on the current binary. Chapter 14 explains the
commands; this appendix is for looking things up. If this appendix and
`va help` disagree, `va help` wins.

## Invocation forms

| Form | Meaning |
| --- | --- |
| `va` | Print grouped help and exit 0. It does this inside a package too; use `va build` or `va run` to build the package entry. |
| `va ENTRY` | Build the entry file, like `va build ENTRY`. |
| `va <command> [arguments] [options]` | Run a command. |
| `va help [COMMAND]` | Grouped help, or one command's help. |
| `va -h`, `va --help` | Grouped help. |
| `va -V`, `va --version`, `va version` | Print the version, for example `va 0.1.0`. |
| `va <command> -h`, `va <command> --help` | That command's help. |

An unknown command prints grouped help plus a one-line error (with a
did-you-mean suggestion for close spellings) and exits 2. A missing required
argument exits 2 with usage and an example. A missing explicitly named path exits 2.

## Global options

Accepted on every command, before or after the command name.

| Option | Meaning |
| --- | --- |
| `--color <auto\|on\|off\|always\|never>` | Color output, default `auto`. `on` = `always`, `off` = `never`. Non-empty `NO_COLOR` disables color when no flag is given. |
| `--message-format <human\|json>` | Diagnostic/output format, default `human`. |
| `--json` | Shorthand for `--message-format=json` where JSON output exists. |
| `-v`, `--verbose` | Show progress and timing. |
| `-q`, `--quiet` | Suppress informational output and warnings. |
| `-h`, `--help` | Show help. |

## Compile options

Accepted by `build`, `run`, `check`, `test`, `bench`, and `dump`, unless
noted. `ENTRY` is a `.va` file; omitted, the manifest decides: `bin` is
the executable root, `entry` the importable module, else the defaults
the convention entry beside the manifest: `main.va`, `lib.va`,
`index.va`. No `src/main.va` or `src/lib.va` default.

| Option | Meaning |
| --- | --- |
| `-t`, `--target <ARCH-OS[-ABI]>` | Target, for example `x86_64-linux`, `x86_64-linux-gnu`, or `wasm32-wasi`. The ABI is the libc opt-in. Resolution: explicit ABI flag, then manifest ABI on OS match, then manifest `[targets] default`, then host with ABI `none`. See `va targets` and `va env`. Also on `lex`, `lsp`, and `env`. |
| `--static` | Link libc statically (`gnu`/`musl` only; dynamic by default there). Linux `none` is already static. |
| `--cpu <CPU>` | CPU to generate code for, for example `generic`, `x86-64-v3`, or `native`. Default is the portable baseline for the target. `native` and `x86-64-v3` are opt-ins: the binary then needs that CPU. Also on `env`. |
| `--mode <debug\|release-safe\|release-fast\|release-small>` | Build mode, default `debug`. The language fact is `builtin.optimize`; there is no `builtin.mode`. |
| `--release-safe` | Optimized, all safety checks kept. |
| `--release-fast` | Optimized for speed; same arithmetic and safety checks as every mode, `debug_assert` stripped. |
| `--release-small` | Optimized for size, safety checks kept. |
| `--freestanding` | Build without a hosted runtime. |
| `--sanitize <address,leak,thread,undefined>` | Enable sanitizer checks. |
| `-g`, `--debug-info` | Emit debug info. |
| `-W<WARN>` | Warning policy, for example `-Werror`, `-Wno-unused`, `-Wno-deprecated`. |
| `--error-limit <N>` | Stop after N errors, default 20. `0` means all. |
| `--check-deps` | Analyze every declaration in dependencies, not only the ones this program reaches. Default: build analyzes reached code, check analyzes all own-package code plus reached dependency code. |
| `-l <LIB>` | Link against a library. Repeatable. |
| `-o`, `--output <FILE>` | Output path. `build`/`run` only, plus `dump`. Default: entry file stem, plus `.exe` on Windows or `.wasm` for wasm. `dump` default is stdout. |

## Project commands

| Command | Usage | Notes | Exit codes |
| --- | --- | --- | --- |
| `new` | `va new <NAME>` | Create package `NAME` with `va.toml`, `main.va` beside it, and `src/`. Prints `created package NAME` and the next step. | 0, 1, 2, 101 |
| `init` | `va init [NAME]` | Initialize a package in this directory. Name defaults to the directory name. | 0, 1, 2, 101 |

## Compile commands

| Command | Usage | Notes | Exit codes |
| --- | --- | --- | --- |
| `build` | `va build [ENTRY] [options]` | Compile to an executable. Default name is the entry stem, or the package name for a package build. | 0 success, 1 compile failure, 2 usage, 101 panic |
| `run` | `va run [ENTRY] [options] [-- ARGS...]` | Compile and run. Everything after `--` goes to the program. | The program's own code; 1 compile failure, 2 usage, 101 panic |
| `check` | `va check [PATH...] [--lint] [--fix] [options]` | Type-check selected roots plus their import graph, every declared `[targets] supported` target in turn (`--target` narrows to one), no binary. No path or `.` selects the current package. `--lint` adds configured lint families, `--fix` applies verified machine fixes (implies `--lint`, `--dry-run` previews), `- --stdin-path PATH` checks stdin. Batch summary separates selected roots from dependencies. No `-o`. | 0 clean or warnings only, 1 errors or `-Werror`, 2 missing path/no package/usage, 101 panic |
| `test` | `va test [ENTRY] [options]` | Run `test "name" { ... }` blocks. Extra option: `--filter <TEXT>`. JSON: one object per test plus a summary. | 0 all passed, 1 failures or compile failure, 2 usage |
| `bench` | `va bench [ENTRY] [options]` | Run `bench "name" { ... }` blocks. Extra option: `--filter <TEXT>`. | 0, 1, 2 |

## Source tools

| Command | Usage | Notes | Exit codes |
| --- | --- | --- | --- |
| `fmt` | `va fmt [PATH...] [--check]` | Format selected files; no path or `.` selects the current package, `-` is stdin to stdout. Traversal skips hidden, ignored, build-output, and nested-package files; explicit files always process. Batch continues past parse errors with a summary. `--check` verifies only, `--error-limit` spans the invocation. | 0 clean, 1 parse error or would-change, 2 missing path/no package/usage |
| `doc` | `va doc [PATH...] [--message-format=json]` | Generate API documentation from `///` comments for selected files (package default). HTML on stdout, or a JSON array of `name`/`kind`/`doc` objects, with a `file` field in batch mode. | 0, 1 parse error, 2 missing path/no package/usage |
| `dump` | `va dump [ENTRY] [--mir \| --llvm \| --asm \| --builtin] [-o FILE]` | Print MIR (default), LLVM IR (`--llvm`, alias `--llvm-ir`), assembly, or the builtin target facts (`--builtin`, no entry needed). Choose only one. There are no `--emit-*` flags. | 0, 1, 2, 101 |
| `lex` | `va lex [PATH...]` | Print the token stream with byte offsets for selected files (package entry by default). Accepts `-t`. | 0, 1 parse error, 2 missing path/no package/usage |
| `explain` | `va explain <CODE>` | Explain a diagnostic code, for example `va explain E0307`. Unknown code exits 1. | 0, 1, 2, 101 |
| `lsp` | `va lsp` | Language server over stdio. Accepts `-t`. Editors launch this. | 0, 1, 2, 101 |

## Package commands

See chapter 10 for the package model. All of these operate on the package in
the current directory.

| Command | Usage | Notes | Exit codes |
| --- | --- | --- | --- |
| `add` | `va add <NAME> <PATH>` | Add a path dependency. Updates `va.toml` and `va.lock`. | 0, 1, 2, 101 |
| `remove` | `va remove <NAME>` | Remove a dependency. | 0, 1, 2, 101 |
| `update` | `va update [--registry DIR]` | Resolve and lock dependencies in `va.lock`. Status note: `--registry` is accepted but not honored yet; set `VA_REGISTRY` to choose the registry directory. There is no hosted registry yet, only the local directory form. | 0, 1, 2, 101 |
| `publish` | `va publish [--dry-run] [--registry DIR]` | Publish this package to a registry directory. `--dry-run` previews files and hash, writes nothing. | 0, 1, 2, 101 |

## Meta commands

| Command | Usage | Notes | Exit codes |
| --- | --- | --- | --- |
| `completions` | `va completions <bash\|zsh\|fish>` | Print shell completions to stdout. Other shell names exit 2. | 0, 1, 2, 101 |
| `env` | `va env [--target <ARCH-OS[-ABI]>] [--mode <MODE>] [--release-safe\|--release-fast\|--release-small] [--static]` | Print version, lib path, std path, cache dir, the resolved target with the source of each part, linkage, and whether libc is linked. | 0, 1, 2, 101 |
| `targets` | `va targets [--mode <MODE>] [--release-safe\|--release-fast\|--release-small]` | List supported targets with ABI and optimize, one per line. Every arch and OS pair is listed with its default ABI plus the explicit libc and no-CRT variants. Listing a target does not mean the hosted runtime runs there; see chapters 11 and 12. | 0, 1, 2, 101 |
| `help` | `va help [COMMAND]` | Grouped help, or one command's help. Unknown command exits 2. | 0, 1, 2, 101 |
| `version` | `va version` | Print the version. Same as `va -V` and `va --version`. | 0, 1, 2, 101 |

Supported targets: `x86_64`, `aarch64`, `riscv64`, `x86`, `arm`, and
`wasm32`, each for `linux`, `macos`, `windows`, `freebsd`, `wasi`, and
`freestanding`, written as `ARCH-OS` or `ARCH-OS-ABI` (for example
`aarch64-linux`, `x86_64-linux-gnu`, `wasm32-wasi`). The ABI is `gnu`,
`musl`, `msvc`, or `none`. Selecting `gnu`, `musl`, or `msvc` opts
into that libc and auto-links it from a sysroot (`VA_SYSROOT` or the
usual prefixes), failing plainly if it cannot be found. `none` links
no libc: static with direct syscalls on Linux, dynamic `libSystem`
as the OS interface on macOS, dynamic `kernel32` with no CRT on
Windows. `msvc` links the UCRT and is unverified until tested with a
Windows SDK. A project default goes in `va.toml` as a full triple:
`[targets] default = "x86_64-linux-gnu"`.

## Exit codes, summarized

| Code | Meaning |
| --- | --- |
| 0 | Success. For `test`/`bench`, everything passed. Warnings alone still exit 0. |
| 1 | Compile failure, test failure, parse error, `fmt --check` would-change, enforced lint finding, warnings under `-Werror`, unknown `explain` code. |
| 2 | Usage error: unknown command or option, invalid option value, missing argument. |
| 101 | Panic. For `va run`, the program's panic. |
| other | `va run` forwards the program's own exit code. |

## Environment variables

`VA_SYSROOT` points at a sysroot containing the selected libc
development files, used when a `gnu` or `musl` target auto-links
libc. Without it, the usual multiarch and musl prefixes are searched.

| Variable | Effect |
| --- | --- |
| `NO_COLOR` | Non-empty disables color when no `--color` flag is given. |
| `VA_BACKTRACE` | `0` suppresses panic backtraces. `1` or `full` shows them (the default). |
| `VA_REGISTRY` | Registry directory for resolving version dependencies. Without it, a `registry` directory beside the package root is used. |
| `VA_CACHE_DIR` | Where the build cache lives. Without it, `$XDG_CACHE_HOME/va`, else `~/.cache/va`. |
| `VA_NO_CACHE` | `1` disables the build cache. |
| `VA_STDLIB_DIR` | Directory holding the standard library packages (`<dir>/mem/lib.va` and siblings), overriding the toolchain layout search. |
| `VA_LIB` | Library directory `va env` reports, and from which it derives the reported std path. |
| `VA_LLVM_DIR` | Directory holding the LLVM tools (`opt`, `llc`, `lld`) the compiler invokes. |
| `VA_CHECK_PROFILE` | Set to print where `va check` spends its time, per target. |
| `VA_VERIFY_UB_FREE` | `1` makes `va check` also generate each target's LLVM IR and run the strict UB-containment scan on it. Builds always scan initial and optimized IR. |
