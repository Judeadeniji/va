# V∆

**VA** is a systems programming language with explicit memory, no garbage
collector, no borrow checker, and a compiler that explains itself. The name is
stylized **V∆** in display text; the CLI, file extension (`.va`), and package
manifest (`va.toml`) use lowercase `va`.

VA is young and moving fast. The compiler works, the standard library is
growing, and there is no stability promise yet: syntax and library APIs can
change between commits. Do not use it for production code you cannot afford to
rewrite. Do use it if you want to see what a language looks like when nothing
is hidden: no hidden allocations, no hidden copies, no hidden control flow,
and errors as ordinary values in the function signature.

## What it looks like

```va
const fmt = @import("fmt")
const io = @import("io")
fn main(): void | io.IoError {
    fmt.println("hello {}", [42])?
    return
}
```

Even printing can fail, so `main` says so, and `?` propagates the error.
That honesty is the point: predictable cost, explicit memory, structured
concurrency, checked operations that panic instead of corrupting memory, and
a runtime that does not depend on libc.

## Build the compiler

For now you build VA from a checkout. The compiler is written in OCaml,
built with dune, and generates code through LLVM, so you need OCaml, dune,
and the LLVM tools installed.

```sh
dune build
cp _build/default/src/main.exe ~/bin/va
va version
va run hello.va
```

One tool does everything: `va new` and `va init` create packages, `va build`,
`va run`, `va check`, `va test`, and `va bench` compile and verify programs,
`va fmt`, `va check --lint`, `va doc`, and `va lsp` cover source tooling, and
`va explain E0307` explains any diagnostic code the compiler prints.
Run `va help` for the full list.

## Learn it

- [The VA Book](docs/book/README.md) teaches the language from the beginning,
  with examples compiled and run against the current compiler.
- The design lives in [`docs/`](docs/README.md), one document per area, with
  numbered decisions and open questions. Start at
  [`docs/00-vision.md`](docs/00-vision.md).
- Editor support lives in [`editors/`](editors/): a VS Code extension with
  language server support, and a tree-sitter grammar.

## Standard library

Packages under [`stdlib/`](stdlib/) today: backdrop, collections, fmt, fs,
io, math, mem (with the `mem.heap` allocators), os, process, string, sync,
testing, thread, and time.
Young and incomplete, like the rest of the language, and growing in the open.

## Governance & Security

- [`GOVERNANCE.md`](GOVERNANCE.md) covers how VA decisions are proposed,
  ratified, and recorded during `0.x`.
- [`SECURITY.md`](SECURITY.md) covers how to report vulnerabilities privately.

## License

MIT License
