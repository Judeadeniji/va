File suffix filtering: a module is its generic file plus the target
variants the file names select. Excluded files are not parsed for
this target; a declared-target matrix check parses each file on the
targets that select it, and exits nonzero if any declared target
fails.

  $ mkdir -p app/src
  $ cat > app/va.toml <<'EOF'
  > name = "app"
  > version = "0.1.0"
  > [targets]
  > default = "x86_64-linux-none"
  > supported = ["x86_64-linux-none", "x86_64-windows-none"]
  > EOF
  $ cat > app/src/main.va <<'EOF'
  > const platform = @import("./platform")
  > fn main(): i32 { return platform.value() }
  > EOF
  $ printf 'pub fn value(): i32 { return helper() }\n' > app/src/platform.va
  $ printf 'fn helper(): i32 { return 42 }\n' > app/src/platform_linux.va
  $ printf 'fn helper(): i32 { return @@@ }\n' > app/src/platform_windows.va

The syntax error is in a file excluded on Linux, so the Linux build
runs; the matrix check selects it for Windows, reports it against
that file, and exits nonzero:

  $ ../../src/main.exe run app/src/main.va; echo "run=$?"
  run=42
  $ ../../src/main.exe check app/src/main.va >check.out 2>&1; echo "check=$?"
  check=1
  $ grep -E 'check .* (ok|failed)|platform_windows' check.out
  check x86_64-linux-none ok
  check x86_64-windows-none failed:
    --> $TESTCASE_ROOT/app/src/platform_windows.va:1:27
    --> $TESTCASE_ROOT/app/src/platform_windows.va:1:28
    --> $TESTCASE_ROOT/app/src/platform_windows.va:1:29

Fixing the Windows file makes every declared target pass:

  $ printf 'fn helper(): i32 { return 7 }\n' > app/src/platform_windows.va
  $ ../../src/main.exe check app/src/main.va 2>/dev/null; echo "check=$?"
  check x86_64-linux-none ok
  check x86_64-windows-none ok
  check=0

A misspelled suffix warns and selects the file for no target, instead
of silently including it everywhere:

  $ printf 'fn helper(): i32 { return 1 }\n' > app/src/platform_linxu.va
  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va 2>&1 | grep -o 'misspelled target suffix'; true
  misspelled target suffix
  $ rm app/src/platform_linxu.va

Duplicate names across selected files are one module error naming
both files; the same name in an excluded variant is fine:

  $ printf 'pub fn value(): i32 { return 1 }\n' > app/src/platform_unix.va
  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va 2>&1 | grep -o 'duplicate declaration of `value`.*platform.va and .*platform_unix.va'; true
  duplicate declaration of `value`: it is declared in both $TESTCASE_ROOT/app/src/platform.va and $TESTCASE_ROOT/app/src/platform_unix.va
  $ ../../src/main.exe check --target x86_64-windows-none app/src/main.va 2>/dev/null; echo "windows=$?"
  windows=0
  $ rm app/src/platform_unix.va

A directory module is every selected file in the directory. With no
file selected for a target, the error names the target and the files
that exist:

  $ mkdir -p app/src/plat
  $ printf 'pub fn value(): i32 { return 1 }\n' > app/src/plat/impl_windows.va
  $ cat > app/src/main.va <<'EOF'
  > const plat = @import("./plat")
  > fn main(): i32 { return plat.value() }
  > EOF
  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va 2>&1 | grep -o 'has no files for target x86_64-linux-none'; true
  has no files for target x86_64-linux-none
  $ printf 'pub fn value(): i32 { return 2 }\n' > app/src/plat/impl_linux.va
  $ ../../src/main.exe run app/src/main.va; echo "run=$?"
  run=2

An untaken top-level import does not load its module, so a module
with no files for this target behind a dead branch is not an error
here; the matrix check still catches it on its own target:

  $ cat > app/src/main.va <<'EOF'
  > const builtin = @import("builtin")
  > if builtin.os == builtin.Os.windows {
  >     const plat = @import("./plat")
  > }
  > fn main(): i32 { return 0 }
  > EOF
  $ rm app/src/plat/impl_linux.va
  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va 2>/dev/null; echo "linux=$?"
  linux=0
  $ ../../src/main.exe check app/src/main.va 2>/dev/null; echo "matrix=$?"
  check x86_64-linux-none ok
  check x86_64-windows-none ok
  matrix=0

Selecting twice, by suffix and by a top-level builtin branch in the
same file, warns:

  $ cat > app/src/main.va <<'EOF'
  > const plat = @import("./plat")
  > fn main(): i32 { return plat.value() }
  > EOF
  $ cat > app/src/plat/impl_linux.va <<'EOF'
  > const builtin = @import("builtin")
  > if builtin.os == builtin.Os.linux {
  >     pub fn value(): i32 { return 2 }
  > } else {
  >     pub fn value(): i32 { return 3 }
  > }
  > EOF
  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va 2>&1 | grep -o 'already selected by its file name suffix'; true
  already selected by its file name suffix
