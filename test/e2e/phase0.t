Package entry point: `va build` and `va run` with no file argument build
the package default entry (src/main.va), linked with no libc. An explicit
file argument overrides it.

  $ mkdir -p src
  $ printf 'fn main(): i32 { return 42 }\n' > src/main.va
  $ printf '[package]\nname = "app"\nversion = "0.1.0"\nedition = "2026"\n' > va.toml
  $ ../../src/main.exe build
  $ ./app; echo "exit=$?"
  exit=42
  $ ../../src/main.exe run; echo "run_exit=$?"
  run_exit=42
  $ printf 'fn main(): i32 { return 7 }\n' > other.va
  $ ../../src/main.exe build other.va
  $ ./other; echo "explicit_exit=$?"
  explicit_exit=7
  $ ../../src/main.exe check; echo "check_exit=$?"
  check_exit=0
  $ if command -v readelf >/dev/null 2>&1; then readelf -l ./other | grep -q INTERP || echo "no libc: yes"; fi
  no libc: yes

A va.toml `entry` key overrides the convention, and a directory with no
entry point gets a plain-language error:

  $ mkdir -p ../custom && cd ../custom
  $ printf '[package]\nname = "c"\nversion = "0.1.0"\nedition = "2026"\nentry = "app.va"\n' > va.toml
  $ printf 'fn main(): i32 { return 11 }\n' > app.va
  $ ../../src/main.exe run 2>/dev/null; echo "custom_exit=$?"
  custom_exit=11
  $ mkdir -p ../empty && cd ../empty
  $ ../../src/main.exe build; echo "empty_exit=$?"
  error: no entry point found for `va build`. Pass a file, for example `va build main.va`, or create src/main.va in your package (or set `entry` in va.toml)
  empty_exit=2
