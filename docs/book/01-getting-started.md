# Getting started

This chapter gets you from nothing to a running VA program. You will build the
compiler, look at what its command line tool can do, write a hello world program
and take it apart line by line, create a package, and learn the handful of
commands you will use every day. Along the way you will meet two ideas that
shape the whole language: errors are ordinary values, and nothing happens that
the source does not say.

## What VA is

VA is a systems language. That means it is meant for programs where the machine
is part of the problem: operating system components, servers, embedded firmware,
game engines, compilers, and command line tools that must start fast and stay
predictable. Programs like these care about exactly how much memory they use,
when it is freed, and what happens when something fails. VA is designed so those
questions have explicit answers in the source code.

Five commitments define the language.

**Explicit memory.** There is no garbage collector. Memory comes from places
you name: a stack frame, a region with a lexical lifetime, or an allocator you
pass in. There is no hidden default allocator (chapter 8).

**Errors as values.** A function that can fail says so in its return type, and
the failure is a value the caller handles, usually by propagating it with the
`?` operator. There are no exceptions unwinding through your program from
somewhere you cannot see. Chapter 7 is devoted to this, and you will see the
basics in the hello world program below, because even printing can fail.

**Structured concurrency.** When a program starts concurrent work, that work has
an owner and a scope, and the scope does not end until the work does. Threads
are not fire and forget. Chapter 12 explains the model.

**No hidden runtime.** What runs is what you wrote, plus a small amount of
support code for things like panic reporting. There is no background thread
pool you did not start.

**Checked operations panic, and no libc.** In debug, release-safe, and
release-small builds, integer overflow panics cleanly instead of wrapping;
out of bounds indexing panics in every build mode. Manual allocator
ownership is a contract, not a proof: safe VA code can still double free
and use freed memory, and freeing with the wrong allocator, length, or
alignment can corrupt memory, because the compiler does not track heap
ownership. VA does not claim zero undefined behavior for safe code today.
Unsafe operations exist but are fenced off and visible (chapter 13), and
chapter 8 states the exact guarantee. The runtime does not depend on the C
library; hosted programs talk to the operating system directly, so VA also
works freestanding.

## Building the compiler

VA is young, so for now you build the compiler from a checkout of its
repository. The compiler is written in OCaml and built with dune, the OCaml
build tool, and it generates code through LLVM, so you need OCaml, dune, and the
LLVM tools on your machine.

From the root of the checkout:

```sh
dune build
```

That produces the compiler binary at `_build/default/src/main.exe`. Put it on
your `PATH` under the name `va`, for example by copying or symlinking it into a
directory already on your `PATH`:

```sh
cp _build/default/src/main.exe ~/bin/va
va version
```

```text
va 0.1.0
```

Everything in this book assumes the compiler is available as `va`. The language
is called VA in prose; the command, the file extension (`.va`), and the package
manifest (`va.toml`) are all lowercase `va`.

## The `va` command

One tool does everything: creating packages, compiling, running, testing,
formatting, and inspecting programs. Run `va help` to see the full list. The
commands are grouped by purpose:

- Project: `va new` creates a package in a new directory, `va init` initializes
  one in the current directory.
- Compile: `va build` compiles to an executable, `va run` compiles and runs, `va
  check` type checks the declared targets without building, `va test` runs
  test blocks, and `va bench` runs bench blocks.
- Source tools: `va fmt` (format), `va check --lint` (lint findings), `va check --fix` (verified fixes), `va doc`, `va dump`
  (intermediate representation), `va lex`, `va explain` (diagnostic codes), and
  `va lsp` (language server).
- Packages: `va add` adds a path dependency, `va remove` removes one, `va
  update` resolves and locks dependencies, and `va publish` publishes the
  package to a registry.
- Meta: `va completions`, `va env`, `va targets`, `va help`, and `va version`
  describe the tool itself.

Every command has its own help: `va help run` shows the run options, and so on.
That help, with appendix C, is the reference for options this book only names.
Running `va` with no arguments prints the help, and `va hello.va` is shorthand
for building that entry file.

Two habits will serve you well: `va check` is the fast feedback loop, and when
a diagnostic carries a code such as `E0307`, `va explain E0307` explains it.

## Hello, world

Create a file called `hello.va` with this complete program:

```va
const fmt = @import("fmt")
const io = @import("io")
fn main(): void | io.IoError {
    fmt.println("hello {}", [42])?
    return
}
```

Run it:

```sh
va run hello.va
```

```text
hello 42
```

That is more machinery than hello world in most languages, and every piece of it
is there for a reason. Let us take it line by line.

```va-fragment
const fmt = @import("fmt")
const io = @import("io")
```

These two lines are fragments of the program above. Importing a module is an
ordinary binding: `@import` is a compiler intrinsic (built in operations are
spelled with `@`) and returns the module as a value, which `const` binds
permanently. Nothing is imported implicitly and there is no prelude in scope.
Here `fmt` provides formatted printing and `io` the I/O error type. Both are
standard library packages, imported by short name; chapter 11 tours the
library, and chapter 10 explains the import mechanism itself.

```va-fragment
const io = @import("io")
fn main(): void | io.IoError {
    return
}
```

This fragment is the entry point signature, with a body that does nothing.
Every VA program has a `main`. The
return type `void | io.IoError` reads as "either nothing, or an I/O error":
`void` is no useful value, and `|` builds an error union. Failure is part of
the type, visible to every caller, and `main` is no exception.

```va-fragment
const fmt = @import("fmt")
const io = @import("io")
fn main(): void | io.IoError {
    fmt.println("hello {}", [42])?
    return
}
```

This fragment is the whole program again, and its printing line does the
work. `fmt.println` takes a format string and an
array of arguments. The `{}` in the string is a placeholder, and `42` fills it,
which is why the output is `hello 42` and not `hello {}`. `println` adds a
newline at the end.

Printing can fail (the terminal can close, the pipe can break), so
`fmt.println` returns an error union too, and `?` handles it: on success,
continue; on failure, return the error from the current function immediately.
That is why `main` declares `io.IoError`: the signature must admit what `?` can
hand back. Chapter 7 explains this properly.

Standard output is buffered: line-buffered on a terminal, so each line
appears as it is printed, and block-buffered when it is piped or redirected
to a file. The buffer is flushed when the program exits, when `main` returns
an error, and before a panic message, so output is not lost. Standard error
is never buffered. One visible consequence: if you redirect both streams to
the same file, an error line can appear before earlier standard output lines
that were still in the buffer. Chapter 2 shows this with a program that
prints to both.

Note what is missing: there is no semicolon. VA statements end at the newline.

```va-fragment
fn main(): void {
    return
}
```

This fragment returns from `main` with no value, matching the `void` half
of the return type. Returns are always explicit in VA: a function does not
quietly return its last expression. If a function returns something, a `return`
statement says what.

## Creating a package

Single files are fine for experiments, but real programs live in packages.
Create one:

```sh
va new myapp
cd myapp
va run
```

```text
created package myapp
next: cd myapp && va run
```

The `va run` after that prints nothing and exits successfully. The new package
contains exactly two files. The first is the manifest, `va.toml`:

```toml
name = "myapp"
version = "0.1.0"
edition = "2026"

[dependencies]
```

The manifest names the package, its version, the language edition, and its
dependencies (none, yet). The second file is the entry point, `main.va`, beside the manifest
(an empty `src/` directory waits for the package's other modules):

```va
fn main(): i32 {
    const answer = 42
    return answer - 42
}
```

This `main` returns an `i32` (a 32 bit signed integer), which becomes the exit
code. `42 - 42` is `0`, success, which is why `va run` printed nothing. The
scaffold is deliberately minimal. Replace it with the hello world program and
`va run` prints `hello 42`.

A library package has the same manifest with `entry = "lib.va"` and a
`lib.va` entry holding `pub` declarations other packages can use,
implementation modules in `src/`. The standard library packages are
laid out exactly this way, each with its own `va.toml` and `lib.va`. A package that depends on
a library names it in the `[dependencies]` table of its `va.toml` (for a
local library, `mylib = { path = "../mylib" }`) and imports it by name with
`@import("mylib")`. Chapter 10 covers packages and imports in full.

## The everyday commands

With a package in place, five commands cover daily work.

`va run` compiles the package and runs it. You can also run a single file, as
with `va run hello.va`, and pass arguments to the program after a `--`
separator, as in `va run main.va -- --port 8080`.

`va build` compiles without running and leaves an executable behind. Building a
single file names the executable after the file: building `hello.va` produces
`hello`. Building a package names the executable after the package: building
`myapp` produces `myapp`. On Windows the name gains an `.exe` suffix, and a
WebAssembly target produces a `.wasm` file. Use `-o` to choose the output path
yourself:

```sh
va build hello.va -o greeting
./greeting
```

```text
hello 42
```

`va check` type checks the program and reports errors, but produces no
executable. It is the command to run while you are still fixing type errors, and
the one editors effectively run for you.

`va test` runs the test blocks in your code. A fresh package has none:

```sh
va test
```

```text
0 tests
```

Chapter 2 adds real tests and shows the output when they pass.

`va fmt` formats source files in place, in the canonical style this book
follows. It needs a path: `va fmt src` formats a directory of source files,
and `va fmt main.va` formats one file. `va fmt --check src` only reports,
exiting with a failure code if anything would change, which suits continuous
integration.

### Which file is the entry point?

Without a file argument, the manifest decides: `bin` is the executable
root and `entry` is the module other packages import, and they can be
different files. Without either key, the convention entry beside the
manifest applies: `main.va` for a program, `lib.va` for a library
(`index.va` beside the manifest also works). There is no
`src/main.va` or `src/lib.va` default: a file under `src/` is the
entry only when `entry` or `bin` names it explicitly. The entry is
the executable only when it defines `main`; otherwise the package
is library-only and `va run` says so. More than one possible default
entry warns and names the fix. Naming a file always wins:
`va run hello.va` runs that file regardless of any manifest.
`va package --json` prints the resolved root, entry, and bin.

### Build modes

By default, `va build` and `va run` use the debug mode: no optimization,
and every safety check switched on. Three release modes trade optimization
and size differently, selected with a flag of the same name or with
`--mode`. Build modes change performance and diagnostics, never the
meaning of your arithmetic: plain integer overflow panics in every mode.

- `--release-safe`: optimized, with all safety checks kept, including overflow
  and bounds checks.
- `--release-fast`: optimized hardest for speed, with the same arithmetic and
  safety checks as every other mode. Only `debug_assert` is stripped. The
  manual ownership contract above applies in every mode.
- `--release-small`: optimized for size, with safety checks kept.

For example:

```sh
va build --release-fast hello.va -o hello-fast
./hello-fast
```

```text
hello 42
```

Develop in debug mode, where mistakes panic with a clear message. Ship in a
release mode. The arithmetic contract is the same in all of them, so the choice
is about speed, size, and debug information, not about which checks you keep.

### Inspecting your program

`va dump` prints an intermediate representation of your program. With no
flag, or with `--mir`, it prints the mid level representation. The other
flags are `--llvm` for the LLVM form, `--asm` for assembly, and `--builtin`
for the target facts for the selected target and mode, with no source file
needed. Pass at most one of the four. You will not need these while
learning, but the compiler will show its work when asked.

## Exit codes and the shapes of `main`

Programs and tools communicate success and failure through exit codes, and VA
keeps the set small:

- `0`: success.
- `1`: compile failure, test failure, or `main` returning an error.
- `2`: usage error, such as an unknown command or a bad flag.
- `101`: the program panicked.

`va run` exits with the program's own exit code, so a program returning `3`
makes `va run` exit with `3`. A compile error makes it exit with `1`, and `va
nonsense` exits with `2`.

You have seen two shapes of `main`. There are three.

A `main` returning `void` always succeeds, as far as the exit code is concerned.
This complete program does nothing and exits with `0`:

```va
fn main(): void {
    return
}
```

A `main` returning an integer uses that integer as the exit code. This complete
program exits with `3`:

```va
fn main(): i32 {
    return 3
}
```

A `main` returning `void | E`, for some error type `E`, exits with `0` on
success. If it returns an error, the runtime prints a message and the program
exits with `1`. This complete program defines its own error type, returns it,
and fails:

```va
enum(error) MyError {
    Bad,
}
fn fail(): void | MyError {
    return MyError.Bad
}
fn main(): void | MyError {
    fail()?
    return
}
```

Running it prints the following to standard error and exits with `1`:

```text
error: main returned an error
```

The `enum(error)` declaration and `?` propagation are chapter 2 and 7 material.
For now, notice the shape: the error travels from `fail`, through `main`, to the
runtime, as a value at every step.

## Common mistakes

VA diagnostics are written to teach: each names the problem, points at the
exact spot, and usually says what to write instead. Two newcomer mistakes have
dedicated diagnostics.

### Semicolons

If you come from C, Rust, or Java, your fingers will type semicolons. This
complete program is wrong on purpose:

```va
fn main(): i32 {
    const x = 42;
    return x - 42
}
```

Saved as `main.va` and compiled, it produces:

```text
error[E0101]: semicolons are not used in VA. End each statement with a newline instead
  --> main.va:2:17
  |
2 |     const x = 42;
  |                 ^
```

Delete the semicolon. Statements end at newlines, and that is the whole rule.

### `let`

If you come from Rust or JavaScript, you will reach for `let`. This complete
program is also wrong on purpose:

```va
fn main(): i32 {
    let x = 42
    return x - 42
}
```

The compiler answers:

```text
error[E0115]: `let` is not VA syntax. Write `const x = 42` for a value that never changes, or `var x = 42` if it changes
  --> main.va:2:5
  |
2 |     let x = 42
  |     ^^^
```

VA bindings start with `const` or `var` (plus `comptime const` for
compile-time values, in chapter 3). `const` binds a value that never
changes, and `var` binds one that can. Chapter 3 explains the difference
and why the language forces you to choose. When in doubt, start with `const`; the compiler
will tell you if the value needed to change.

## Summary

VA is a systems language with explicit memory, errors as values, structured
concurrency, no hidden runtime or allocator, checked operations that panic instead of
corrupting memory, manual ownership stated as a contract, and no libc
dependency. The compiler is a single tool, `va`, built
from a checkout with `dune build`. `va new` creates a package with a `va.toml`
manifest, a `main.va` entry beside it, and `src/` for other modules; a
library package declares `entry = "lib.va"`. `va run`, `va build`,
`va check`, `va test`, and `va fmt` are the daily commands. The manifest's
`bin` key names the executable root and `entry` the importable module,
with defaults when neither is set (chapter 10), executables are named after
the file or package unless you pass `-o`, and build modes range from debug to
release-fast, with the same arithmetic contract in every mode. Standard
output is line-buffered on a terminal and block-buffered otherwise, flushed
on exit; standard error is never buffered. `main` returns `void`, an integer
exit code, or an error union,
and exit codes are `0`, `1`, `2`, and `101`. Statements end at newlines,
bindings are `const` or `var`, and printing is a fallible operation whose error
you propagate with `?`.

## Exercises

1. Build the compiler, put `va` on your `PATH`, and run `va help` and `va help
   build`. Find the flag that selects the release-safe mode without looking back
   at this chapter.
2. Create a package with `va new`, replace `main.va` with the hello world
   program, and run it with `va run`. Then build it with `va build` and run the
   executable directly. What is the executable called, and why?
3. Change the hello world program to print your name and a number of your
   choice, keeping the `{}` placeholder. Then remove the argument array entirely
   and predict what the compiler will say before you run `va check`.
4. Write a complete program whose `main` returns `i32` and exits with code `7`.
   Verify the code from your shell (for example with `echo $?` after running
   it).
5. Take the scaffold program from `va new` and deliberately add a semicolon and,
   separately, change `const` to `let`. Read both diagnostics, then fix the
   program and format it with `va fmt`.
