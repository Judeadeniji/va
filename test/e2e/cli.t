CLI user experience: bare va prints help, per-command help, friendly errors.

  $ ../../src/main.exe | head -5; echo exit=$?
  va — the VA compiler
  
  Usage:
    va <command> [arguments] [options]
    va [ENTRY]            build the package entry (or ENTRY)
  exit=0
  $ ../../src/main.exe help | head -1
  va — the VA compiler
  $ ../../src/main.exe -h | head -1
  va — the VA compiler
  $ ../../src/main.exe --help | head -1
  va — the VA compiler
  $ ../../src/main.exe help build | head -8
  va build — Compile a program to an executable
  
  Usage:
    va build [ENTRY] [options]
  
  Examples:
    va build
    va build main.va -o app
  $ ../../src/main.exe build --help | head -1
  va build — Compile a program to an executable
  $ ../../src/main.exe -V
  va 0.1.0
  $ ../../src/main.exe --version
  va 0.1.0
  $ ../../src/main.exe version
  va 0.1.0
  $ ../../src/main.exe bogus; echo exit=$?
  va — the VA compiler
  
  Usage:
    va <command> [arguments] [options]
    va [ENTRY]            build the package entry (or ENTRY)
  
  Project:
    new            Create a new package
    init           Initialize a package in this directory
  
  Compile:
    build          Compile a program to an executable
    run            Compile and run a program
    check          Type-check declared targets, no building
    test           Run test blocks
    bench          Run bench blocks
  
  Source tools:
    fmt            Format VA source
    fix            Format, then report lint warnings
    lint           Report lint warnings
    doc            Generate API documentation
    dump           Print the intermediate representation
    lex            Print the token stream
    explain        Explain a diagnostic code
    lsp            Run the language server over stdio
  
  Packages:
    add            Add a path dependency
    remove         Remove a dependency
    update         Resolve and lock dependencies
    publish        Publish this package to a registry
    package        Show resolved package entry points
  
  Meta:
    completions    Print shell completions
    env            Show compiler environment paths and target facts
    targets        List supported targets with ABI and optimize
    help           Show help
    version        Show the version
  
  Examples:
    va new myapp && cd myapp && va run
    va build --release-fast -o app
    va check -Werror
    va explain E0307
  
  Build modes:
    debug (default)   no optimization, all safety checks
    release-safe      optimized, all safety checks kept
    release-fast      optimized for speed, same checks, debug_assert off
    release-small     optimized for size, safety checks kept
  
  Run va help <command> for command options. va -V shows the version.
  
  Exit codes:
    0 success · 1 compile/test failure · 2 usage error · 101 panic
    `va run` exits with the program's own exit code.
  error: unknown command `bogus`
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe buld; echo exit=$?
  va — the VA compiler
  
  Usage:
    va <command> [arguments] [options]
    va [ENTRY]            build the package entry (or ENTRY)
  
  Project:
    new            Create a new package
    init           Initialize a package in this directory
  
  Compile:
    build          Compile a program to an executable
    run            Compile and run a program
    check          Type-check declared targets, no building
    test           Run test blocks
    bench          Run bench blocks
  
  Source tools:
    fmt            Format VA source
    fix            Format, then report lint warnings
    lint           Report lint warnings
    doc            Generate API documentation
    dump           Print the intermediate representation
    lex            Print the token stream
    explain        Explain a diagnostic code
    lsp            Run the language server over stdio
  
  Packages:
    add            Add a path dependency
    remove         Remove a dependency
    update         Resolve and lock dependencies
    publish        Publish this package to a registry
    package        Show resolved package entry points
  
  Meta:
    completions    Print shell completions
    env            Show compiler environment paths and target facts
    targets        List supported targets with ABI and optimize
    help           Show help
    version        Show the version
  
  Examples:
    va new myapp && cd myapp && va run
    va build --release-fast -o app
    va check -Werror
    va explain E0307
  
  Build modes:
    debug (default)   no optimization, all safety checks
    release-safe      optimized, all safety checks kept
    release-fast      optimized for speed, same checks, debug_assert off
    release-small     optimized for size, safety checks kept
  
  Run va help <command> for command options. va -V shows the version.
  
  Exit codes:
    0 success · 1 compile/test failure · 2 usage error · 101 panic
    `va run` exits with the program's own exit code.
  error: unknown command `buld`. Did you mean `build`?
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe build --bogus; echo exit=$?
  error: unknown option --bogus for `va build`
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe build --colr=always; echo exit=$?
  error: unknown option --colr for `va build`. Did you mean --color?
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe lex; echo exit=$?
  error: `va lex` needs FILE.
  Usage: va lex <FILE>
  Example: va lex main.va
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe explain; echo exit=$?
  error: `va explain` needs CODE.
  Usage: va explain <CODE>
  Example: va explain E0307
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe explain E9999; echo exit=$?
  error: unknown diagnostic code E9999
  exit=1
  $ ../../src/main.exe completions bash | head -2
  # bash completion for va
  _va() {
  $ ../../src/main.exe completions zsh | head -1
  #compdef va
  $ ../../src/main.exe completions fish | head -1
  complete -c va -n '__fish_use_subcommand' -a build -d 'Compile a program to an executable'
  $ ../../src/main.exe completions tcsh; echo exit=$?
  error: unknown shell `tcsh`: expected bash, zsh, or fish
  exit=2
  $ mkdir existing && cd existing && ../../../src/main.exe init && ls && ../../../src/main.exe run; echo exit=$?
  initialized package existing
  next: va run
  main.va
  src
  va.toml
  exit=0

--cpu is opt-in plumbing to opt and llc; the default stays the portable
baseline, and bad values fail plainly.

  $ cd ..
  $ ../../src/main.exe env --cpu x86-64-v3 | grep '^cpu:'
  cpu: x86-64-v3 (from --cpu flag)
  $ ../../src/main.exe env | grep '^cpu:'
  cpu: portable baseline for the target (no --cpu given)
  $ ../../src/main.exe dump --builtin --cpu x86-64-v3 | grep simd_bits
  simd_bits: 256
  $ ../../src/main.exe dump --builtin | grep simd_bits
  simd_bits: 128
  $ printf 'fn main(): i32 {\n return 42\n}\n' > cpu.va
  $ ../../src/main.exe build --release-fast --cpu x86-64-v3 cpu.va -o cpu-v3 && ./cpu-v3; echo exit=$?
  exit=42
  $ ../../src/main.exe build --cpu 'bad name!' cpu.va -o cpu-bad 2>&1 | head -1; echo done
  error: invalid --cpu value `bad name!`: expected a CPU name such as generic, x86-64-v3, or native. The default is the portable baseline for the target; native and x86-64-v3 are opt-ins because the binary then needs that CPU
  done
  $ ../../src/main.exe build --cpu banana cpu.va -o cpu-bad 2>&1 | grep -c 'may not be a CPU LLVM knows'; echo done
  1
  done
