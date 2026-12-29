# 0079: Builtin target facts, ABI selection, and no libc by default

Status: Accepted (user rulings 2026-12-29; M1 to M4 implemented 2026-12-29)

## Context

`builtin` exposed `os`, `arch`, `endian`, `ptr_bits`, `mode`, and
`compiler_version` as branch conditions, but the values did not
materialize at runtime: printing `builtin.arch` or `builtin.ptr_bits`
produced invalid LLVM, and there was no way to ask which C ABI a
program had opted into, because the target had no ABI dimension at
all. Linux targets silently used the `unknown-linux-gnu` LLVM triple
even though VA links no libc by default. This decision settles the
fact surface, the defaults, and the pruning rule that later slices
implement in full.

The governing principle is unchanged and now explicit: **no libc by
default, libc opt-in.** A VA program links no C library unless the
programmer asks for one, by selecting a C ABI target and linking the
library. A default Linux build that depends on libc is a bug.

## Decision

### D1: WASI is an OS, and the ABI is its own fact

`builtin.Os` is `{ linux, macos, windows, freebsd, wasi, freestanding }`.
WASI is an operating system value, not an ABI value and not a flavour
of freestanding. `builtin.Abi` is a separate closed enum:
`{ gnu, musl, msvc, none }`. The ABI fact names the C ABI the program
opted into. `none` means no C ABI was selected and no C library is
implied.

### D2: `builtin.optimize`, not `builtin.mode`

The build-mode fact is `builtin.optimize`, of type
`builtin.Optimize { debug, release_safe, release_fast, release_small }`.
`builtin.mode` and `builtin.BuildMode` do not exist; using either is a
plain diagnostic that names `builtin.optimize` or `builtin.Optimize`.
The `--mode` command line flag and the `--release-safe`,
`--release-fast`, and `--release-small` flags keep their names. Only
the language surface was renamed.

### D3: Pruning must be proven by target facts alone

A branch may skip type checking only when the target facts alone
prove it dead. Any non-target part of the condition is treated as
unknown, not as true or false, and the reasoning is three-valued:
a known false conjunct kills a conjunction, a known true disjunct
settles a disjunction, and anything else is unknown and checked.

The example that fixes the semantics is
`if TRACE && builtin.os == .linux`, where `TRACE` is an ordinary
runtime value. On Windows the OS fact is false, so the conjunction is
false whatever `TRACE` is, and the branch body is skipped without
type checking. On Linux the OS fact is true and `TRACE` is unknown,
so the branch is checked, even if `TRACE` happens to be false at
runtime. The rule is not causal and does not ask why the branch would
run; it asks only what the target facts prove.

M2 implements the general three-valued rule. Every provably dead
branch is removed: target-proven branches are spliced before type
checking, and branches dead for non-target reasons (constant flags,
`builtin.optimize`) are type checked under a literal condition and
removed when MIR lowering folds it. The same rule applies to `else`,
`else if`, `switch` arms, `while`, and top-level `if`. Aliases
(`const os = builtin.os`) and single-return helpers
(`fn is_linux(): bool { return builtin.os == .linux }`, including a
helper taking the fact as a parameter) carry target facts. Conditions
are always checked: a pruned `if` keeps its condition as a discarded
statement, and switch case labels are validated before an arm may be
skipped, so a misspelled variant is an error on every target.
Top-level `if` selects imports, types, extern declarations, and other
declarations; a target-proven dead import is not loaded, and a
checked dead branch's declarations are type checked but not spliced
into the module.

### D4: Facts are not user-settable

There is no flag, manifest key, or source form that overrides a
builtin fact. The facts describe the compilation the compiler is
actually performing. To compile for different facts, compile for a
different target or mode.

### D5: The enums are closed

`Os`, `Arch`, `Abi`, `Endian`, and `Optimize` are closed. Users
cannot add variants, and a `switch` over one must cover every variant
or have an `else` arm. A misspelled variant is an error that lists
the real variants; it never folds to false and disappears. Adding a
variant is a language change, because it can break exhaustive
switches in existing code.

### D6: Facts are per compilation

Facts are fixed for one compilation: one target, one ABI, one
optimize value. A multi-target build is several compilations, each
with its own facts. There is no runtime query that could disagree
with the compile-time facts, because runtime reads materialize as
the same constants.

### D7: Declared targets and unspecified dependencies

A package may declare the targets it supports. A dependency that
does not specify targets applies to every declared target. Building
several declared targets happens sequentially first (M3); a parallel
build matrix is a later optimization, not part of the semantics.

### D8: Default ABIs, and what they link

| OS | Default ABI | Explicit alternatives |
| --- | --- | --- |
| linux | `none` | `gnu`, `musl` |
| windows | `none` | `msvc` |
| macos | `none` | none |
| freebsd | `none` | none |
| wasi | `none` | none |
| freestanding | `none` | none |

Targets are written `<arch>-<os>` or `<arch>-<os>-<abi>`, for example
`x86_64-linux`, `x86_64-linux-gnu`, `x86_64-windows-none`, and
`wasm32-wasi`. The canonical target name always includes the ABI:
`x86_64-linux-none`. The LLVM triple follows the ABI:
`x86_64-unknown-linux` for `none`, `x86_64-unknown-linux-gnu` and
`x86_64-unknown-linux-musl` for the libc ABIs, and
`x86_64-pc-windows-msvc` or `x86_64-pc-windows` on Windows.

Selecting `msvc` is the explicit CRT opt-in: the entry symbol
becomes `WinMainCRTStartup` and the link adds `ucrt.lib` from the
Windows SDK, while VA still defines the entry symbol and links
`/nodefaultlib` so no CRT startup is pulled in. The default Windows
build is `none`: `va_start` entry, `kernel32` only, no CRT.

Selecting `gnu` or `musl` is the libc opt-in and auto-links that libc
from a sysroot (`VA_SYSROOT`, else the usual multiarch and musl
prefixes), failing plainly with the searched directories when it
cannot be found. There is no silent fallback to a no-libc link, and
`-lc` under ABI `none` is an error naming the fix, so the ABI fact
always reports what was actually linked. Linux `gnu`/`musl` links
dynamically by default with `--static` as the opt-in; Linux `none`
is static with direct syscalls; macOS `none` links `libSystem`
dynamically as the OS interface only; Windows `none` links
`kernel32` dynamically with no CRT; Windows `msvc` links the UCRT
dynamically and remains unverified until tested with a Windows SDK.
When libc is linked, the runtime uses libc startup (the C `main`
entry, so CRT initialization, stdio flush, and exit handlers run)
and pthread threading, so a spawned VA thread can call libc safely.

The project default target is a full triple in `[targets] default`
in `va.toml`; there is no separate `[target]` section. Precedence:
`--target` with an explicit ABI wins; `--target` without an ABI
takes the manifest ABI when the manifest OS matches the flag OS,
else the OS default `none`; no flag takes the manifest default; no
manifest default takes the host arch and OS with ABI `none`.
`va env` prints the resolved triple and the source of each part.

The runtime memory routines (`memcpy`, `memmove`, `memset`,
`memcmp`, and the internal compare) carry the LLVM `nobuiltin`
attribute so loop-idiom recognition cannot rewrite their byte loops
into calls to themselves. They are weak definitions only when no
libc is linked; with libc opted in, the libc symbols are used.

macOS is the documented exception in form, not in principle. Raw
syscalls are not a stable interface on macOS, so `libSystem` is the
OS interface, in the same role as raw syscalls on Linux and
`kernel32` on Windows. Using it is not a libc dependence in the VA
sense, and the macOS ABI fact remains `none`.

## The fact surface

`@import("builtin")` exposes, per compilation:

- `builtin.os: builtin.Os`
- `builtin.arch: builtin.Arch`
- `builtin.abi: builtin.Abi`
- `builtin.endian: builtin.Endian`
- `builtin.ptr_bits: u8` (32 or 64)
- `builtin.optimize: builtin.Optimize`
- `builtin.compiler_version: str`
- `builtin.target_name: str` (the canonical `<arch>-<os>-<abi>` name)
- `builtin.os.is_unix(): bool`, true for linux, macos, and freebsd,
  false for windows, wasi, and freestanding

All of these are ordinary values as well as branch conditions.
Runtime reads materialize as constants: enum facts as their variant
tag in declaration order, `ptr_bits` as an integer, and the string
facts as string literals. `va dump --builtin` prints the facts for
the selected target and mode and needs no entry file. `va targets`
lists targets with their ABI and the selected optimize value, and
`va env` shows the resolved target, the source of each part, linkage, and whether libc is linked.

## Findings recorded with M1

Linux: a hello-world build is statically linked with no dynamic
section and no `NEEDED` entries. It does not depend on libc. The
runtime keeps a weak reference to C `exit` so that a program which
does link libc flushes C stdio on the way out; a weak reference
pulls in no library by itself.

Windows: M2 makes the default ABI `none`. The entry symbol is
`va_start`, the link imports only `kernel32` through a synthesized
import library, and no CRT is linked. `x86_64-windows-msvc` is the
explicit CRT opt-in described in D8.

WASI: the target parses, the facts report `wasi`, and a wasm32-wasi
build produces a WebAssembly module. The hosted WASI runtime layer
(fd writes through the WASI syscalls) does not exist yet, so output
on that target is currently a no-op, like freestanding. That is a
recorded limitation, not a silent promise.

## Consequences

- Conditional compilation can branch on the C ABI, so libc-specific
  code is gated on the opt-in that enables it.
- Printing or storing a builtin fact works, and exhaustive switches
  over `Os` and `Abi` are checked.
- The Linux default triple no longer claims a GNU libc the program
  does not link.
- Adding an OS or ABI variant later is a breaking change for
  exhaustive switches, by design (D5).
- M3 landed 2026-12-29: declared targets in `[targets] supported`
  (full triples) plus `check = "all" | "host" | "none"`, sequential
  matrix `va check` at the current optimize value with source
  sharing, `--target` narrowing printed, identical diagnostics and
  warnings deduplicated, dependency target promises validated, and
  unspecified dependencies noted and checked against the project
  targets. Parallelism and result caching are later optimizations.
  Measured on this machine with fmt/collections/string imported:
  one target 0.60s, four declared targets 2.29s sequential.
- M4 landed 2026-12-29: file suffix filtering. An import names a
  module made of its generic file plus selected target variants
  (`_<os>`, `_<arch>`, `_<os>_<arch>`, `_unix`, `_unix_<arch>`, exact
  builtin spellings, no ABI suffix); a directory import is every
  selected file in the directory. Excluded files are not read or
  parsed for that target; the declared-target matrix parses each
  file on the targets that select it and exits nonzero if any
  declared target fails. Duplicate names across selected files name
  both files; a module with no selected file errors naming the
  target; a near-miss suffix (`_linxu`) warns and selects for no
  target; suffix plus top-level builtin branch in one file warns as
  redundant double selection. Untaken top-level imports load
  nothing. Four-target check profiled with fmt/collections/string
  imported: 2.31s total, about 0.58s per target, of which manifest
  and import-graph checking is about 80ms and load, typecheck, and
  MIR lowering about 500ms, repeated per target including stdlib
  modules. `VA_CHECK_PROFILE=1` prints the split. Parallelism and
  result caching remain later optimizations, not done. Split
  profile measured 2026-12-29 (fmt/heap/collections/string, four
  targets, about 0.65s per target): MIR lowering and its flow,
  escape, and must-consume checks about 490ms (76%), manifest and
  import-graph about 105ms (16%), load about 19ms, typecheck about
  17ms, other about 9ms. Check needs MIR: the E05xx flow, escape,
  and must-consume diagnostics and the unreachable warning are
  produced by the MIR passes, so removing MIR from check would
  silently drop them. Each module is MIR-lowered twice (once for
  diagnostics, once with imported type layouts for codegen);
  skipping the second lowering in check-only mode is the obvious
  next optimization, not yet done.
- M5 landed 2026-12-29: every complete program in the book (143
  programs plus 8 companion files) checked against x86_64 linux,
  windows, and macos, aarch64 linux, freestanding, and wasm32 wasi
  by `tools/check_book_examples.py`. Linux and aarch64: 131 pass,
  12 fail, all 12 the intentional common-mistakes programs. Windows,
  macOS, and WASI: 126 pass, 17 fail, the extra 5 being thread
  examples, now status-noted in chapter 12 as Linux-only today.
  Freestanding: 33 pass, the rest hosted programs rejected with the
  hosted-runtime diagnostic as chapter 13 teaches. The modules
  chapter's stale directory rule (index.va only) was corrected to
  the M4 every-selected-file rule.
- Linking verification status: Linux `gnu` dynamic and static are
  tested, including a spawned thread calling libc. `musl` (no
  sysroot here), macOS, and Windows including `msvc` remain
  unverified until tested with the relevant sysroot, SDK, or OS;
  they fail plainly rather than falling back silently.
- The libc opt-in proposal below was approved with changes and
  implemented: default target is a full triple in `[targets]`,
  precedence is flag ABI, then manifest ABI on OS match, then OS
  default `none`, printed by `va env`.

## Proposal before M3: libc opt-in must be one explicit fact

The problem: today `x86_64-linux-gnu` records an ABI but links no
libc unless `-lc` is also passed, so the ABI fact can silently mean
"no libc linked", and `-lc` on a `none` target links a libc the ABI
fact denies. Both directions hide the truth.

Proposal: the ABI selection is the opt-in, and it is sufficient.

- `gnu` and `musl` targets link the matching libc automatically,
  using the target sysroot (`--sysroot` or the discovered default),
  with the dynamic linker and startup objects that libc requires.
  If the sysroot or libc is not found, the build fails with a plain
  error naming the missing piece; it never falls back to a no-libc
  link.
- `msvc` already links `ucrt.lib` (M2); it gains the same
  fail-plainly rule when the SDK import library is missing.
- `none` targets link no C library, and `-lc` (or any C library
  link flag) on a `none` target is an error that names the fix:
  select the ABI that matches the libc, for example
  `--target x86_64-linux-gnu`.
- A manifest may declare the ABI once (`[target] abi = "gnu"` in
  `va.toml`) so a project that needs libc says so in one place;
  `--target` overrides it for one build. There is no separate
  `libc = true` switch to disagree with the ABI.
- When libc is linked, the runtime uses libc startup and threading
  (the C interop design), and `builtin.abi` reports the ABI that was
  actually linked. When it is not, `builtin.abi` is `none` and the
  binary has no libc dependency, which tests assert.
- Library output stays open: building VA code as a static or shared
  library callable from C is a separate output kind with its own
  entry and initialization rules, and nothing in the ABI selection
  above assumes an executable entry point.

## No declaration file (2026-12-29)

A declaration file at `stdlib/builtin/index.va` was tried and
removed the same day. Placeholder initializers such as
`pub const os: Os = .linux` read as defaults and are wrong on
every other target, even though they were never emitted. `builtin`
is compiler-generated only, like Zig's `@import("builtin")` and
the file Go's toolchain generates for `runtime.GOOS`: no folder
under `stdlib/`, nothing to drift. `va dump --builtin` inspects
the generated facts, and editor hover and completion use the
compiler's synthetic member list (`os`, `arch`, `abi`, `endian`,
`optimize`, `ptr_bits`, `compiler_version`, `target_name`). A
stray `builtin` folder in a stdlib tree is ignored, never loaded.
