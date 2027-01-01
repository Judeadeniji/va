# Systems programming and FFI

VA is a systems language, which means it can talk to the machine and
to foreign code: C libraries, inline assembly, raw memory, volatile
device registers. It also means those powers are fenced. The safe
subset of VA panics on the hazards the compiler checks, instead of
corrupting memory. Manual allocator ownership is a contract, not a proof: safe VA
code can still double free and use freed memory. Double free, use after free, mismatched allocator, length, or alignment,
reading uninitialized memory obtained through `unsafe`, and forged views
can corrupt memory. Every operation that needs a fact the compiler cannot
prove sits behind an `unsafe` block where a reviewer can find it. Chapter 8, [Memory](08-memory.md), introduced `unsafe`; this chapter puts it to
work at the boundary with C and with hardware.

One design point frames everything here: C is a guest, not the host.
VA's runtime and standard library do not link libc. On Linux the
platform layer makes direct syscalls; on other systems it binds to
the operating system's own library. C enters your program only when
you declare it and link it, and this chapter shows exactly how.

## Calling C

An `extern "c"` declaration names a foreign function with the C
calling convention and no name mangling. Here is `puts` from libc:

```va
extern "c" fn puts(s: [*:0]u8): i32

fn main(): i32 {
    unsafe {
        _ = puts("hi")
    }
    return 0
}
```

Run it with libc opted into through the ABI. Selecting `gnu` or
`musl` is the opt-in, and the compiler links that libc itself:

```sh
va run --target x86_64-linux-gnu prog.va
```

Output:

```text
hi
```

Three things to notice:

- The parameter type is `[*:0]u8`, a null-terminated many-pointer to
  bytes. C strings are not VA strings: a `str` is a pointer plus a
  length with no terminator, while C expects a terminator and no
  length. The distinct type makes the conversion visible. A string
  literal can be passed where `[*:0]u8` is expected, because the
  compiler knows its contents and terminates it.
- The call sits inside `unsafe`. Calling foreign code is one of the
  operations that requires it, because the compiler cannot check what
  the other side does with the pointers you hand it.
- Linking is explicit, and the ABI is the switch. The default ABI is
  `none`, which links no libc at all, so the declaration type-checks
  but the link fails with an undefined symbol error naming `puts`.
  Selecting a `gnu` or `musl` target opts into that libc and links it
  automatically, so `builtin.abi` always reports what was actually
  linked. Asking for `-lc` under ABI `none` is an error naming the
  fix, for the same reason. Other libraries still link with `-l`,
  repeatable, as with a C compiler.

Leave out the `unsafe` block and the compiler stops you at the call
site:

```text
error[E0400]: call to extern function `puts` requires an unsafe block
```

The declaration itself is safe to write. Only the call needs the
fence, which keeps the dangerous moment local and greppable.

Not every VA type can cross. A vector is not a C type, so a
`vec(f32, 4)` parameter or return on an `extern "c"` declaration
is a compile error, and so is a vector hiding inside a struct,
array, or callback signature in that declaration, or passed as a
variadic argument. The diagnostic names the fix: pass a pointer
to the lanes or an array instead. The same rule applies in the
other direction to exported functions, below.

Return values cross the boundary as ordinary VA values. `strlen`
returns a `usize`, which is C's `size_t`:

```va
const fmt = @import("fmt")
const io = @import("io")

extern "c" fn strlen(s: [*:0]u8): usize

fn main(): void | io.IoError {
    var n: usize = 0
    unsafe {
        n = strlen("hello")
    }
    fmt.println("{}", [n])?
    return
}
```

Run with `va run --target x86_64-linux-gnu prog.va`. Output:

```text
5
```

A variadic C function is declared with a trailing `...`, and the
extra arguments are passed as written:

```va
extern "c" fn printf(fmt: [*:0]u8, ...): i32

fn main(): i32 {
    unsafe {
        _ = printf("n=%d\n", 42)
    }
    return 0
}
```

Run with `va run --target x86_64-linux-gnu prog.va`. Output:

```text
n=42
```

Status note on what `extern` does not do yet. There are no
`extern` variables: `extern "c" var x: i32` is a parse error, so a
C global is reached through a C accessor function or not at all.
There is no C header import and no binding generator; every
declaration is written by hand, so a signature that disagrees with
the C side is your bug and the compiler cannot catch it. Passing a
VA function value as a C callback is not supported in this
version: a VA function value is not a plain C function pointer,
and handing one to a C function that calls it crashes instead of
being rejected. Wrap the callback direction in C, or restructure
so VA calls C and not the reverse. A `#[c]` struct (below) can be
passed and returned by value; that path is exercised against libc
on Linux `gnu`, and is unverified on the other ABIs.

Keep the `unsafe` block as small as the call itself, as above: compute
inside, assign out, and do the rest of your work in safe code. Say why
the call is sound in a comment when it is not obvious: which pointers
are valid, who owns the memory, and what the foreign side promises.

Memory returned by C is explicit memory. If a C function hands you a
pointer, it is freed by the matching C function, never by VA's
allocator, and the pairing belongs in your wrapper where a reader can
see it. VA does not claim zero undefined behavior for safe code, and
nothing at all is guaranteed across the boundary. Inside `unsafe`, and on the far side of an `extern`
call, you are responsible for the invariants the compiler normally
checks.

## Exporting to C

The boundary runs both ways. A `pub extern "c"` function with a body
is exported under its plain name, callable from C:

```va
const fmt = @import("fmt")
const io = @import("io")

pub extern "c" fn va_answer(): i32 {
    return 42
}

fn main(): void | io.IoError {
    var answer = 0
    unsafe {
        answer = va_answer()
    }
    fmt.println("{}", [answer])?
    return
}
```

Output:

```text
42
```

Calling it from VA still requires `unsafe`, even though you wrote the
body yourself. The rule is about the calling convention boundary, not
about who wrote the code: an `extern "c"` function may be called from
anywhere, with arguments the compiler did not check, so calls to it
are fenced uniformly. If a panic unwinds into an exported function,
it stops at the boundary and ends the process with exit code 101
rather than unwinding through C frames.

## Two calling conventions

VA has two calling conventions, and they make different promises.

Calls between VA functions use VA's own internal convention. It is
documented and versioned: the current form is internal ABI version
1. Within one ABI version it is stable, so compilation units built
for the same version and target agree on how arguments and results
travel. It never changes silently. Before VA 1.0 it may change, but
only with an explicit ABI version bump that says what changed and
what breaks; at 1.0 it freezes. One honest limit: the compiler does
not expose or check the ABI version yet. There is no `va env` field
for it and no marker in object files, so today the version is a
documented promise, not something the linker verifies. Note that
this internal ABI version is not the `gnu`, `musl`, `msvc`, or
`none` choice in a target triple. That choice names which C library
you opted into, and `builtin.abi` reports it.

Calls across the C boundary use the platform C convention, which is
stable per platform. That is the convention `extern "c"` declares
and exported functions follow, in both directions.

Two things the internal ABI version does not promise. The default
layout of a VA struct or union can still change between compiler
releases; `#[c]` is how you ask for the platform layout. And the
standard library's internal binary form is not stable across
releases either, because it is compiled from source with your
program. When file-level assembly arrives, assembly written
against the internal convention will be tied to an ABI version,
while assembly written against `extern "c"` will follow the
platform C convention.

## errno

C reports many failures through `errno`. VA captures it immediately
after each `extern "c"` call, before anything can overwrite it, and
exposes it through the `os` package:

```va
const fmt = @import("fmt")
const os = @import("os")
const io = @import("io")

extern "c" fn access(path: [*:0]u8, mode: i32): i32

fn main(): void | io.IoError {
    var r: i32 = 0
    unsafe {
        r = access("/nonexistent-va-probe", 0)
    }
    fmt.println("{} {}", [r, os.errno()])?
    return
}
```

Run with `va run --target x86_64-linux-gnu prog.va`. Output:

```text
-1 2
```

The call failed with `-1`, and `os.errno()` is `2`, the captured
`ENOENT`. Before any foreign call it reads `0`.

`os.errno()` returns an `i32`: the captured value from the most recent
foreign call on this thread, or zero if there has not been one. Read
it right after the call that may have failed, inside the same wrapper
that makes the call, and turn it into a proper VA error value before
returning to safe code. Do not let raw errno values leak through your
API; your callers should see your error set, not C's.

## Layout: matching C structs

Passing a struct to C means agreeing on its byte layout. A plain VA
struct has fields in declaration order with natural alignment, which
is deterministic, but the guarantee you want at the FFI boundary is
explicit. The `#[c]` attribute requests the platform C layout:

```va
const fmt = @import("fmt")
const io = @import("io")

#[c]
struct Pair { a: u8, b: u32 }

fn main(): void | io.IoError {
    fmt.println("{} {}", [@size_of(Pair), @offset_of(Pair, b)])?
    return
}
```

Output:

```text
8 4
```

The `u8` field takes one byte, three bytes of padding follow so the
`u32` lands on its natural alignment, and the struct is eight bytes.
That is the layout a C compiler produces for the equivalent struct,
which is the point. Use the intrinsics from Chapter 9, `@size_of`,
`@align_of`, and `@offset_of`, to assert layout assumptions at compile
time where a mismatch would otherwise corrupt memory silently.

The opposite choice also exists. `#[packed]` removes padding entirely,
for wire formats and hardware register blocks where bytes sit exactly
where the specification puts them:

```va
const fmt = @import("fmt")
const io = @import("io")

#[packed]
struct Pair { a: u8, b: u32 }

fn main(): void | io.IoError {
    fmt.println("{} {}", [@size_of(Pair), @offset_of(Pair, b)])?
    return
}
```

Output:

```text
5 1
```

Packed fields may be unaligned, so the compiler generates accesses
that tolerate it. Reach for `#[packed]` only when an external format
demands it, and `#[c]` whenever a struct crosses into C. A struct with
neither attribute is for VA code only, and its layout is the
compiler's business.

## Conditional compilation with builtin

Platform-specific code needs to know what it is compiling for. The
`builtin` package exposes that as compile-time constants, and
ordinary `if` over them prunes the dead branch before type checking
the branch bodies. There is no preprocessor. Unlike every other
package, `builtin` has no folder under `stdlib/` and no source file
to read: the compiler generates it for each compilation, the way
Zig generates `@import("builtin")` and Go's toolchain generates the
file holding `runtime.GOOS`. A source file cannot know the target
being built, so a declaration with placeholder values would only
mislead; the generated facts are the single source of truth, and
`va dump --builtin` prints them for any target. Your editor shows
the same surface on hover from the compiler's own member list:

```va
const fmt = @import("fmt")
const builtin = @import("builtin")
const io = @import("io")

fn main(): void | io.IoError {
    if builtin.os == builtin.Os.linux {
        fmt.println("linux")?
    } else {
        fmt.println("not linux")?
    }
    return
}
```

Output, on Linux:

```text
linux
```

The branch that does not apply is removed entirely. It is still
parsed, so a syntax error in dead platform code cannot rot unnoticed,
but it is not type-checked, so it may reference symbols that only
exist on that platform. That combination is what makes one source
tree work across targets.

Only target facts earn that skipping: `os`, `arch`, `abi`, `endian`,
`ptr_bits`, `simd_bits`, `cpu_has_fma`, and `cpu_has_fp_round`,
including through aliases like
`const os = builtin.os` and helpers like
`fn is_linux(): bool { return builtin.os == builtin.Os.linux }`.
Everything else is treated as unknown when the compiler asks whether
a branch may skip checking. So in
`if TRACE && builtin.os == builtin.Os.linux`, the branch is skipped
on Windows, where the target fact alone proves it dead, and checked
on Linux even when `TRACE` is false. Branches dead for other reasons,
a constant flag or a `builtin.optimize` check, are always
type-checked and then removed. Conditions and switch case labels are
always checked, so a misspelled variant such as `builtin.Os.linx` is
an error on every target. The same rule applies to `else`,
`else if`, `switch` arms, and top-level `if`.

A top-level `if` selects declarations, which is how one file picks
per-platform imports, types, and extern declarations:

```va
const fmt = @import("fmt")
const builtin = @import("builtin")
const io = @import("io")

if builtin.os == builtin.Os.linux {
    type Handle = i32
} else {
    type Handle = i64
}

fn main(): void | io.IoError {
    const h: Handle = 0
    fmt.println("{}", [h])?
    return
}
```

Output:

```text
0
```

An import inside a branch the target facts prove dead is not loaded,
so the other platform's file does not need to exist on this machine.
Check the other target explicitly, for example
`va check --target x86_64-windows prog.va`, to catch errors in the
branch this target skipped.

Declarations dead for non-target reasons, such as a constant flag
or an optimize check, type-check as if the branch were enabled.
The taken branch's declarations become part of the module. The dead
branch's declarations are checked with errors reported and warnings
suppressed, and they may build on each other and on taken
declarations exactly as taken code does: a dead function may use a
dead struct, enum, alias, constant, or function from the same
block, and dead names shadow taken names of the same name while
they are being checked. Nothing dead is exported or compiled, and
taken code cannot see dead declarations. Only declarations may
appear inside a top-level `if`; a statement there is an error,
unless the branch is target-proven dead and skipped entirely.

The same branch form works for the other constants:

```va
const fmt = @import("fmt")
const builtin = @import("builtin")
const io = @import("io")

fn main(): void | io.IoError {
    if builtin.arch == builtin.Arch.x86_64 {
        fmt.println("x86_64")?
    } else {
        fmt.println("other arch")?
    }
    if builtin.ptr_bits == 64 {
        fmt.println("64-bit pointers")?
    }
    return
}
```

Output, on 64-bit x86 Linux:

```text
x86_64
64-bit pointers
```

The full fact list is `os`, `arch`, `abi`, `endian`, `ptr_bits`,
`simd_bits`, `cpu_has_fma`, `cpu_has_fp_round`, `optimize`,
`compiler_version`, and `target_name`, plus
`builtin.os.is_unix()`, which is true for linux, macos, and freebsd
and false for windows, wasi, and freestanding. The enum types are
closed: `Os` is linux, macos, windows, freebsd, wasi, or freestanding,
`Abi` is gnu, musl, msvc, or none, and `Optimize` is debug,
release_safe, release_fast, or release_small. There is no
`builtin.mode`. The fact is `builtin.optimize`, even though the
command line flag is still spelled `--mode`. `builtin.simd_bits`
is the widest native vector register in bits for the target as
configured, as a `u16`: 128 on x86_64 and aarch64, 0 on targets
with no baseline vector unit (wasm32, riscv64, arm, x86), where
vectors scalarize. `--cpu x86-64-v3` raises it to 256 and
`--cpu x86-64-v4` to 512, because those levels fix the vector
width; any other `--cpu` name, `native` included, keeps the
baseline fact, since the exact host width is not a target fact. Branch on it to pick a vector width or path; it
never changes a vector type's size, alignment, or layout (see
[Types](04-types.md)). `builtin.cpu_has_fma` and
`builtin.cpu_has_fp_round` are boolean feature facts, separate from
`builtin.arch`: they say whether the declared target guarantees a
fused multiply-add instruction and float rounding instructions, so
the `@fma` and `@ceil` family of intrinsics can lower without a
math library call. The default x86_64 build has both false;
`--cpu x86-64-v2` sets `cpu_has_fp_round` and `--cpu x86-64-v3`
sets both, and the binary then requires that CPU. On aarch64 both
are true, on wasm32 only `cpu_has_fp_round` is. As with
`simd_bits`, `--cpu native` and model names do not set them: name
the level you require. See [Appendix B](appendix-b-intrinsics.md)
for the intrinsics and the branch shape.

The facts are also ordinary values. They materialize as constants, so
you can store them, switch on them, and print them. A switch over a
builtin enum must cover every variant, or have an `else` arm:

```va
const fmt = @import("fmt")
const builtin = @import("builtin")
const io = @import("io")

fn os_name(os: builtin.Os): str {
    return switch os {
        case Os.linux { "linux" }
        case Os.macos { "macos" }
        case Os.windows { "windows" }
        case Os.freebsd { "freebsd" }
        case Os.wasi { "wasi" }
        case Os.freestanding { "freestanding" }
    }
}

fn main(): void | io.IoError {
    fmt.println("{} {} {} {}", [os_name(builtin.os), builtin.ptr_bits, builtin.target_name, builtin.abi == .none])?
    return
}
```

Output, on 64-bit x86 Linux with the default target:

```text
linux 64 x86_64-linux-none true
```

Printing an enum fact directly, such as `builtin.arch`, prints its
tag number, like any other enum. Switch on it, as above, when you
want a name.

Targets are named architecture, operating system, and optionally ABI,
such as `x86_64-linux`, `x86_64-linux-gnu`, `x86_64-windows-msvc`, or
`wasm32-wasi`. The ABI is the C ABI your program opted into, and it
is the libc switch: there is no separate flag that could disagree
with it. The canonical target name always shows the ABI, as in
`x86_64-linux-none`.

What each ABI links:

| Target | Links |
| --- | --- |
| Linux `none` | Nothing. Static, direct syscalls, no libc. |
| Linux `gnu` / `musl` | That libc, dynamic by default. `--static` links it statically. The `gnu` path is tested; `musl` linking is unverified until tested with a musl sysroot, and fails plainly when none is found. |
| macOS `none` | `libSystem`, dynamic, as the OS interface only. There is no fully static macOS binary and no libc opt-in. Linking is unverified until tested on macOS. |
| Windows `none` | `kernel32`, dynamic, no CRT. Linking is unverified until tested on Windows. |
| Windows `msvc` | The UCRT, dynamic. This is the explicit CRT opt-in, and it is unverified until tested with a Windows SDK. |

`none` means no libc, not always static. Where the operating system
requires its own library, that library is the OS interface, not a
libc dependence of VA code.

When libc is linked, the runtime uses it properly: the C startup code
runs first and initializes libc, VA threads are pthreads so a spawned
thread can call libc safely, and returning from `main` flushes stdio
and runs exit handlers. If the selected libc cannot be found, the
build fails plainly, naming the directories searched. Point
`VA_SYSROOT` at a sysroot containing the libc development files, or
install them. The compiler never silently falls back to a no-libc
link, because then `builtin.abi` would be lying.

A project can set its default target in `va.toml`. The default is a
full triple including the ABI, because the ABI is never guessed:

```toml
[targets]
default = "x86_64-linux-gnu"
```

Target selection, in order:

1. `--target` with an explicit ABI wins outright.
2. `--target` without an ABI takes the manifest ABI when the manifest
   default is for the same OS, and the OS default `none` otherwise.
3. No flag: the manifest `[targets] default`.
4. No manifest default: the host architecture and OS, ABI `none`.

`va env` prints the resolved triple and where each part came from, so
there is never a guess about which target a build used.

A project can also declare every target it supports, as full
triples including the ABI:

```toml
[targets]
default = "x86_64-linux-none"
supported = ["x86_64-linux-none", "x86_64-windows-none", "aarch64-macos-none"]
```

`va check` then type-checks each declared target in turn, at the
current optimize value, and prints one line per target. That is how
a Windows-only branch with a missing symbol fails on a Linux
machine: it is checked for Windows, where it would run. Identical
diagnostics on several targets are reported once with the target
list attached. `va check --target x86_64-linux-none` narrows to one
target and prints which declared targets were not checked. A
project that declares nothing checks only its resolved target.
`check = "host"` or `check = "none"` in `[targets]` opts out of
the full matrix, and every run prints the targets not checked, so
opting out is never silent. `va build` always builds one target.
Checking is more than typechecking: it also runs the flow, escape,
and must-consume analysis, so a frame slice that would dangle or a
join handle nobody joins fails `va check`, not just `va build`.
`VA_CHECK_PROFILE=1 va check` prints where each target's time goes:
manifest, load, typecheck, MIR, and the rest.

Dependencies declare their own supported targets the same way. If a
dependency does not cover a project target it is included for,
`va check` fails naming the dependency, the missing target, and
the targets it declares. A dependency that declares no targets is
unspecified: it is checked against the project targets, and
`va check` prints a note saying so. `va targets`
lists the targets with their ABI, and `va dump --builtin` prints every
fact for a target and mode without needing a source file:

```sh
va targets
va dump --builtin
va dump --builtin --target x86_64-linux-gnu --mode release-fast
va build --target aarch64-linux prog.va
```

### Selecting files by name

A module can split its platform code into files selected by name.
Importing `"./platform"` loads one module made of the generic
`platform.va`, if it exists, plus every variant whose suffix matches
the target:

```text
platform.va                 every target
platform_linux.va           linux
platform_windows.va         windows
platform_unix.va            linux, macos, freebsd
platform_x86_64.va          x86_64, any OS
platform_linux_x86_64.va    linux on x86_64
platform_unix_aarch64.va    a unix OS on aarch64
```

The spellings are exactly the `builtin` spellings: OS names are
`linux`, `macos`, `windows`, `freebsd`, `wasi`, and `freestanding`;
arch names are `x86_64`, `aarch64`, `riscv64`, `x86`, `arm`, and
`wasm32`; `unix` matches linux, macos, and freebsd. There is no ABI
suffix: ABI differences belong in a `builtin.abi` branch, because
the ABI is an opt-in, not a platform.

All selected files are one module, so the generic file can call a
helper that only the Linux file defines, as long as every declared
target selects a file defining it. Two selected files declaring the
same name is a duplicate-declaration error naming both files; the
same name in a Linux file and a Windows file is the normal pattern
and is fine. A directory import, `"./plat"`, is every selected
`.va` file in that directory, with `index.va` as the primary file
when present.

Diagnostics always name the file the code is actually in, with that
file's own line and column: a type error on line 3 of
`platform_linux.va` is reported as `platform_linux.va:3`, never as a
line of the generic file. That holds for several errors at once,
for warnings, for the flow and escape errors found after
typechecking, and for JSON diagnostics, where the span offsets are
relative to the named file.

Excluded files are not read or parsed for the target being built, so
a Windows file can use Windows-only declarations freely. That is
also the trap: a syntax error in `platform_windows.va` is invisible
on Linux until something checks Windows. Declaring the target in
`[targets] supported` is that something: `va check` parses and
type-checks each file on the targets that select it, and exits
nonzero if any declared target fails. A module with no file selected
for a target is an error naming the target and the files that exist.

A file name one or two edits from a real suffix, such as
`platform_linxu.va`, warns as a probable misspelling and is selected
for no target, instead of silently becoming a generic file that
loads everywhere. Rename it to the suffix you meant, or rename it so
its last part is not close to a target name.

Suffix selection applies to imports, never to a file you name
directly. `va run ./ch13/15_freestanding.va` compiles that file on
any target: it is a program you pointed at, not the freestanding
variant of a module called `15`. An entry file still groups with
variants of its whole name, so `15_freestanding_linux.va` beside it
is part of the same module on Linux.

Use one selection mechanism per file. A `platform_linux.va` that
also wraps its declarations in a top-level `if builtin.os == ...`
selects twice, and the two can disagree; the compiler warns. The
suffix is the better tool for whole files, and the branch is the
better tool for a few declarations inside a generic file. An import
inside a top-level branch the target facts prove dead is not loaded
at all, suffixes included.


## Inline assembly

When neither VA nor C can say it, there is inline assembly. It is a
statement taking a template string, and it requires `unsafe`:

```va
const fmt = @import("fmt")
const io = @import("io")

fn main(): void | io.IoError {
    unsafe {
        asm("nop")
    }
    fmt.println("ok")?
    return
}
```

Output:

```text
ok
```

The template is target assembly, Intel syntax on x86. Portable
assembly is not a goal; a block for the wrong architecture is a
compile error, and platform-specific assembly belongs behind a
`builtin.arch` branch. An asm block is assumed to have side effects:
it is never removed or reordered. There is no `volatile` keyword, and
writing `asm volatile("nop")` is a parse error, because the side
effect assumption is already the default.

Outside `unsafe`, asm is refused like any other fenced operation:

```text
error[E0400]: asm requires an unsafe block
```

Operands and clobbers are declared explicitly in the full form, so the
compiler knows what the block reads, writes, and destroys. Outputs
come first in placeholder numbering, then inputs: `{0}` is the first
output, `{1}` the first input when there is one output. An output is
a tied read-write operand: the template reads its current value and
the result is written back into the variable, which must be a plain
variable name. All operands share one type, because they share
registers in the template; literal inputs adopt the output type.

```va
fn main(): i32 {
    var x: i64 = 10
    var y: i64 = 32
    unsafe {
        asm("add {0}, {1}", [x] : outputs, [y] : inputs, "memory" : clobbers)
    }
    return i32(x)
}
```

This exits with status 42. Used as an expression, an asm block yields
its single output value (a tuple for several outputs, nothing for
none), and the write-back still happens:

```va
fn main(): i32 {
    var x: i64 = 5
    const doubled = unsafe { asm("add {0}, {0}", [x] : outputs) }
    return i32(doubled + x)
}
```

This exits with status 20: both `doubled` and `x` are 10 after the
block. AT&T syntax is refused with a migration diagnostic, because
Intel syntax is the documented form on x86: write `mov eax, 42`, not
`mov $42, %eax`. Keep asm blocks tiny, wrap them in a named function
with a comment explaining the contract, and prefer an intrinsic from
[Appendix B](appendix-b-intrinsics.md) when one exists. Bit operations
such as `@clz` and `@pop_count` map to single instructions without
leaving the language.

## Volatile access

Hardware registers and memory shared with devices change outside the
program's control, so the compiler must not cache or elide accesses
to them. VA expresses this with intrinsics, not a type qualifier.
There is no `volatile` keyword:

```va
const fmt = @import("fmt")
const io = @import("io")

fn main(): void | io.IoError {
    var x: i32 = 42
    var seen = 0
    unsafe {
        seen = @volatile_load(&x)
        @volatile_store(&x, 7)
    }
    fmt.println("{} {}", [seen, x])?
    return
}
```

Output:

```text
42 7
```

`@volatile_load(ptr)` reads through the pointer exactly once, and
`@volatile_store(ptr, value)` writes exactly once. Both require
`unsafe`, because both dereference a raw pointer. Keeping the property
at the access site, rather than in the type, means a register block
can be an ordinary struct and only the accesses that need volatile
semantics say so.

## Freestanding builds

A freestanding build has no hosted runtime: no operating system
underneath, no libc, nothing but the core language and the packages
that need no platform layer. It is a flag, not a different language:

```sh
va build --freestanding prog.va
```

This is the mode for kernels, bootloaders, and embedded targets. The
same flag exists on `va run`, though running a freestanding binary
presumes you have somewhere freestanding to run it. This is enforced,
not advisory: importing a hosted package (`os`, `fs`, `thread`,
`process`) in a freestanding build is error E0513 naming the import,
and so is using a hosted member of an otherwise freestanding package,
such as `fmt.println` (stdio), `io.stdout`, `time.now_wall` (the
host clock), or `mem.heap.page`. Formatting into a buffer with
`fmt.format_i64` is fine; printing it is not. The hosted runtime
helpers are omitted from the binary, and `main`'s return value exits
through the architecture's exit syscall where one is known, so a
freestanding binary run on a host terminates with its status instead
of trapping. Structure freestanding-friendly code so the platform
layer is a thin, replaceable edge: pure computation in the middle,
syscalls and device access at the boundary. A hosted import inside a
target-dead `if builtin.os == ...` branch does not fire, which is
exactly how that platform layer is written.

Recall why this works at all: the runtime and standard library never
depended on libc in the first place. The helpers a compiler normally
borrows from C, such as `memcpy` and `memset`, are provided by the VA
runtime itself. Linking libc by selecting a `gnu`, `musl`, or `msvc`
ABI is a choice you make per program, for the libraries you call, not
a foundation VA stands on.

## The unsafe boundary, recapped

[Chapter 8](08-memory.md) listed the operations that require `unsafe`. At the systems
boundary they are:

- Calling an `extern` function, in either direction.
- Inline `asm`.
- Dereferencing raw pointers, including through
  `@volatile_load` and `@volatile_store`.
- Unchecked conversions between bytes and strings, and pointer casts
  that reinterpret memory.

Everything else stays checked, even inside an `unsafe` block: types
still type-check, bounds are still bounds unless you go around them
with a raw pointer. `unsafe` suspends specific guarantees at specific
lines; it does not turn off the language. Auditing a codebase is
therefore a search: find every `unsafe`, and read the comment that
should accompany each one explaining why the operation is sound.

## Common mistakes

- Passing a VA function as a C callback. It is not a C function
  pointer in this version and crashes when C calls it.
- Calling an `extern` function outside `unsafe`. The diagnostic is
  E0400 and names the function; wrap the call, tightly.
- Forgetting the ABI opt-in and chasing the undefined symbol error.
  The declaration is not the link. If the symbol lives in libc, select
  a `gnu` or `musl` target; if it lives in another library, name that
  library with `-l`.
- Passing a `str` where C wants `[*:0]u8`, or the reverse. They are
  different types on purpose. Convert explicitly at the boundary.
- Sending a plain struct to C without `#[c]`. It may happen to match
  today. Assert the layout with `@size_of` and `@offset_of`, or mark
  it and know.
- Writing `asm volatile(...)` or declaring a `volatile` variable.
  Neither keyword exists. Asm has side effects by default, and
  volatile access is `@volatile_load` / `@volatile_store`.
- Printing `builtin.arch` and expecting a name. Enums print as tag
  numbers; switch on the fact to print a name, or print
  `builtin.target_name`.
- Letting `unsafe` blocks grow. One call per block, results assigned
  out, reasoning in a comment.

## Summary

- `extern "c" fn` declares a C function; calls require `unsafe`.
  Nothing links by default: libc is opted into by selecting a `gnu`,
  `musl`, or `msvc` ABI, which auto-links it, and other libraries link
  with `-l`.
- `[*:0]u8` is the null-terminated C string type, distinct from
  `str`. String literals convert at the call site.
- `pub extern "c" fn` with a body exports to C. Calling it from VA
  still requires `unsafe`, and panics stop at the boundary.
- `os.errno()` returns the `i32` captured immediately after the last
  foreign call. Convert it to your own error type in the wrapper.
- `#[c]` gives a struct the platform C layout; `#[packed]` removes
  padding. Check layouts with `@size_of`, `@align_of`, `@offset_of`.
- `builtin.os`, `builtin.arch`, `builtin.abi`, `builtin.ptr_bits`,
  `builtin.simd_bits`, `builtin.cpu_has_fma`,
  `builtin.cpu_has_fp_round`, `builtin.endian`, `builtin.optimize`,
  `builtin.compiler_version`,
  and `builtin.target_name` are per-compilation facts. They drive
  conditional compilation through ordinary `if`, with dead branches
  pruned, and they also work as ordinary runtime values. There is no
  `builtin.mode`; the `--mode` flag keeps its name.
- `asm("...")` is inline assembly inside `unsafe`, with side effects
  assumed and no `volatile` keyword. Vectors cover elementwise work,
  shuffle, select, and reductions (chapter 4).
- `@volatile_load` and `@volatile_store` are the volatile accesses.
- `--freestanding` builds without a hosted runtime. The runtime and
  standard library never link libc; C is a guest you invite per
  program.

## Exercises

1. Declare C's `abs` as `extern "c" fn abs(n: i32): i32`, call it
   inside `unsafe`, and print the result for a negative input. Build
   with the default target and with `--target x86_64-linux-gnu`, and
   compare the failures.
2. Write a `#[c]` struct matching a C struct you know, and assert its
   size and field offsets with the layout intrinsics. Then remove the
   attribute and see whether anything changes on your target.
3. Print a different message per operating system using `builtin.os`
   branches, and cross-compile with `--target` for a second target.
4. Build a hello-world program with `--freestanding`, then add an
   `os` import and read the error.
