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
  error: unknown command `bogus`
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe buld; echo exit=$?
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
  src
  va.toml
  exit=0
