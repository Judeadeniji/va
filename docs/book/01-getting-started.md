# Getting started

## Building the compiler

VA's compiler is written in OCaml and targets LLVM. From a checkout:

```sh
dune build
```

That produces the `va` binary. Check it works:

```sh
va --version
va
```

Bare `va` prints help, grouped by intent: Project, Compile, Source tools,
Packages, Meta. `va help`, `va -h`, and `va --help` do the same. Every
command has its own help:

```sh
va help build
va build --help
```

## Hello world

```va
const fmt = @import("fmt")

fn main(): void | io.IoError {
  fmt.println("hello {}", [42])?
  return
}
```

Run it:

```sh
va run hello.va
```

Output:

```
hello 42
```

Three things to notice:

- `@import("fmt")` loads a package. Imports are values bound with `const`.
- `fmt.println` can fail, so it returns `void | io.IoError`. The postfix `?`
  propagates the error out of `main`.
- `main` may return `void`, an integer exit code, or `void | SomeError`.
  Bare `return` is the success path.

## A new package

```sh
va new myapp
cd myapp
va run
```

`va new` creates a package with a `va.toml` manifest and `src/main.va`.
`va init` does the same in the current directory.

## The everyday commands

```sh
va check            # type-check only, no binary
va build            # compile to an executable
va run              # compile and run
va test             # run test blocks
va fmt              # format source
```

Commands take an optional entry file: `va build prog.va`. Without one, the
entry comes from `va.toml`, else `src/main.va`.

The default binary name is the entry file stem: `prog.va` builds `prog`
(`prog.exe` on Windows, `prog.wasm` for wasm). Use `-o` to choose:

```sh
va build prog.va -o app
```

Build modes: `debug` (default), `release-safe`, `release-fast`,
`release-small`. Safety checks such as overflow and bounds stay on except
where `release-fast` drops costly ones. Undefined behavior is never emitted
in any mode.

Exit codes: 0 success, 1 compile or test failure, 2 usage error, 101 panic.
`va run` exits with the program's own exit code.
