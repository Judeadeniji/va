# Systems programming and FFI

VA is a systems language, which means it can talk to the machine and
to foreign code: C libraries, inline assembly, raw memory, volatile
device registers. It also means those powers are fenced. The safe
subset of VA has zero undefined behavior, and every operation that can
break that guarantee sits behind an `unsafe` block where a reviewer
can find it. Chapter 8, [Memory](08-memory.md), introduced `unsafe`; this chapter puts it to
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

Run it with the C library linked explicitly:

```sh
va run -lc prog.va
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
- Linking is explicit. `-lc` links libc, the same flag convention as
  a C compiler, and it is repeatable for more libraries. Without it,
  the declaration still type-checks, but the link fails with an
  undefined symbol error naming `puts`. VA links nothing behind your
  back.

Leave out the `unsafe` block and the compiler stops you at the call
site:

```text
error[E0400]: call to extern function `puts` requires an unsafe block
```

The declaration itself is safe to write. Only the call needs the
fence, which keeps the dangerous moment local and greppable.

Return values cross the boundary as ordinary VA values. `strlen`
returns a `usize`, which is C's `size_t`:

```va
const fmt = @import("fmt")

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

Run with `va run -lc prog.va`. Output:

```text
5
```

Keep the `unsafe` block as small as the call itself, as above: compute
inside, assign out, and do the rest of your work in safe code. Say why
the call is sound in a comment when it is not obvious: which pointers
are valid, who owns the memory, and what the foreign side promises.

Memory returned by C is explicit memory. If a C function hands you a
pointer, it is freed by the matching C function, never by VA's
allocator, and the pairing belongs in your wrapper where a reader can
see it. The no-undefined-behavior guarantee does not extend across
the boundary. Inside `unsafe`, and on the far side of an `extern`
call, you are responsible for the invariants the compiler normally
checks.

## Exporting to C

The boundary runs both ways. A `pub extern "c"` function with a body
is exported under its plain name, callable from C:

```va
const fmt = @import("fmt")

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

## errno

C reports many failures through `errno`. VA captures it immediately
after each `extern "c"` call, before anything can overwrite it, and
exposes it through the `os` package:

```va
const fmt = @import("fmt")
const os = @import("os")

fn main(): void | io.IoError {
    fmt.println("{}", [os.errno()])?
    return
}
```

Output:

```text
0
```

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
the branch bodies. There is no preprocessor:

```va
const fmt = @import("fmt")
const builtin = @import("builtin")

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

The same branch form works for the other constants:

```va
const fmt = @import("fmt")
const builtin = @import("builtin")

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

`builtin` also exposes `endian`, `mode` (debug or release), and
`compiler_version`. Status note: use these values in branch
conditions, as above. Printing `builtin.arch` or `builtin.ptr_bits`
as a runtime value currently fails in code generation, and comparing
`builtin.compiler_version` does too. The constants exist for
conditional compilation; treating them as ordinary runtime data is
not yet reliable.

Targets are named as architecture and operating system pairs, such as
`x86_64-linux` or `aarch64-macos`. `va targets` lists them, and
`--target` selects one:

```sh
va targets
va build --target aarch64-linux prog.va
```

## Inline assembly

When neither VA nor C can say it, there is inline assembly. It is a
statement taking a template string, and it requires `unsafe`:

```va
const fmt = @import("fmt")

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
compiler knows what the block reads, writes, and destroys. Keep asm
blocks tiny, wrap them in a named function with a comment explaining
the contract, and prefer an intrinsic from
[Appendix B](appendix-b-intrinsics.md) when one exists. Bit operations
such as `@clz` and `@pop_count` map to single instructions without
leaving the language.

Status note: SIMD types and intrinsics are planned, sequenced after
the standard library is stable. Until they land, inline assembly is
the SIMD path.

## Volatile access

Hardware registers and memory shared with devices change outside the
program's control, so the compiler must not cache or elide accesses
to them. VA expresses this with intrinsics, not a type qualifier.
There is no `volatile` keyword:

```va
const fmt = @import("fmt")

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
presumes you have somewhere freestanding to run it. Code that imports
hosted packages such as `os` will not build freestanding, and the
error will say which import pulled the platform in. Structure
freestanding-friendly code so the platform layer is a thin, replaceable
edge: pure computation in the middle, syscalls and device access at
the boundary.

Recall why this works at all: the runtime and standard library never
depended on libc in the first place. The helpers a compiler normally
borrows from C, such as `memcpy` and `memset`, are provided by the VA
runtime itself. Linking libc with `-lc` is a choice you make per
program, for the libraries you call, not a foundation VA stands on.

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

- Calling an `extern` function outside `unsafe`. The diagnostic is
  E0400 and names the function; wrap the call, tightly.
- Forgetting `-lc` and chasing the undefined symbol error. The
  declaration is not the link. If the symbol lives in a library, name
  the library.
- Passing a `str` where C wants `[*:0]u8`, or the reverse. They are
  different types on purpose. Convert explicitly at the boundary.
- Sending a plain struct to C without `#[c]`. It may happen to match
  today. Assert the layout with `@size_of` and `@offset_of`, or mark
  it and know.
- Writing `asm volatile(...)` or declaring a `volatile` variable.
  Neither keyword exists. Asm has side effects by default, and
  volatile access is `@volatile_load` / `@volatile_store`.
- Printing `builtin.arch` to see what you are running on. Branch on
  it instead; the value form is not reliable yet.
- Letting `unsafe` blocks grow. One call per block, results assigned
  out, reasoning in a comment.

## Summary

- `extern "c" fn` declares a C function; calls require `unsafe` and
  an explicit link flag such as `-lc`. Nothing links by default.
- `[*:0]u8` is the null-terminated C string type, distinct from
  `str`. String literals convert at the call site.
- `pub extern "c" fn` with a body exports to C. Calling it from VA
  still requires `unsafe`, and panics stop at the boundary.
- `os.errno()` returns the `i32` captured immediately after the last
  foreign call. Convert it to your own error type in the wrapper.
- `#[c]` gives a struct the platform C layout; `#[packed]` removes
  padding. Check layouts with `@size_of`, `@align_of`, `@offset_of`.
- `builtin.os`, `builtin.arch`, `builtin.ptr_bits`, `builtin.endian`,
  and `builtin.mode` drive conditional compilation through ordinary
  `if`, with dead branches pruned. Branch on them; do not print them.
- `asm("...")` is inline assembly inside `unsafe`, with side effects
  assumed and no `volatile` keyword. SIMD is planned; asm is the path
  until then.
- `@volatile_load` and `@volatile_store` are the volatile accesses.
- `--freestanding` builds without a hosted runtime. The runtime and
  standard library never link libc; C is a guest you invite per
  program.

## Exercises

1. Declare C's `abs` as `extern "c" fn abs(n: i32): i32`, call it
   inside `unsafe`, and print the result for a negative input. Build
   with and without `-lc` and compare the failures.
2. Write a `#[c]` struct matching a C struct you know, and assert its
   size and field offsets with the layout intrinsics. Then remove the
   attribute and see whether anything changes on your target.
3. Print a different message per operating system using `builtin.os`
   branches, and cross-compile with `--target` for a second target.
4. Build a hello-world program with `--freestanding`, then add an
   `os` import and read the error.
