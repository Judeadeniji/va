# Tooling

One binary, grouped help. Bare `va` prints help; `va help <command>` and
`va <command> --help` print subcommand help with grouped options, defaults
marked, and examples.

## Compile and inspect

```sh
va check prog.va        # type-check only
va build prog.va        # binary named prog (prog.exe, prog.wasm)
va build prog.va -o app
va run prog.va -- args  # compile, run, pass args
va dump prog.va         # MIR, the analyzed intermediate form
va dump --mir prog.va
va dump --llvm prog.va  # LLVM IR to stdout
va dump --asm prog.va   # assembly to stdout
va dump --llvm prog.va -o prog.ll
va lex prog.va          # token stream
```

`dump` is the one inspection mechanism. There are no `--emit-*` flags; using
one points you at the `va dump` equivalent.

## Source tools

```sh
va fmt                  # format
va lint                 # report lint warnings
va fix                  # format, then lint
va fix --dry-run
va doc                  # generate API documentation
va explain E0307        # explain a diagnostic code
va lsp                  # language server over stdio
```

## Tests and benchmarks

Test and bench blocks live in source:

```va
fn add(a: i32, b: i32): i32 {
  return a + b
}

test "add" {
  if add(40, 2) != 42 {
    panic("bad")
  }
}

fn main(): i32 {
  return add(40, 2)
}
```

```sh
va test
va bench
va test --json          # machine-readable events
```

## Environment

```sh
va env                  # version, lib and std paths, cache, target
va targets              # supported target triples
va version
va completions bash     # also zsh, fish
```

## Output and exit codes

Color is automatic on a terminal: `--color auto|on|off`, honoring
`NO_COLOR`, `CLICOLOR_FORCE`, and `TERM=dumb`. JSON output is never colored.
Only the severity label and caret are colored in diagnostics; the message
body stays default.

Exit codes: 0 success, 1 compile or test failure, 2 usage error, 101 panic.
