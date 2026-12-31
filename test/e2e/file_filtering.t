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

Every diagnostic from a variant file reports that file's own path,
line, and column, including several errors at once across the
generic and variant files, and in JSON form:

  $ cat > app/src/main.va <<'EOF2'
  > const platform = @import("./platform")
  > fn main(): i32 { return platform.value() }
  > EOF2
  $ printf 'pub fn value(): i32 { return helper() + missing_generic }\n' > app/src/platform.va
  $ printf '// linux variant\nfn helper(): i32 { return missing_a + missing_b }\n' > app/src/platform_linux.va
  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va >diag.out 2>&1; echo "check=$?"
  check=1
  $ grep -oE 'platform(_linux)?\.va:[0-9]+:[0-9]+' diag.out
  platform.va:1:41
  platform_linux.va:2:27
  platform_linux.va:2:39
  $ ../../src/main.exe check --message-format=json --target x86_64-linux-none app/src/main.va 2>&1 | grep -oE '"file":"[^"]*platform(_linux)?\.va","is_primary":true,"start":[0-9]+,"end":[0-9]+,"line":[0-9]+,"column":[0-9]+'
  "file":"$TESTCASE_ROOT/app/src/platform.va","is_primary":true,"start":40,"end":55,"line":1,"column":41
  "file":"$TESTCASE_ROOT/app/src/platform_linux.va","is_primary":true,"start":43,"end":52,"line":2,"column":27
  "file":"$TESTCASE_ROOT/app/src/platform_linux.va","is_primary":true,"start":55,"end":64,"line":2,"column":39

Duplicate basenames in different directories are distinguished by
full path. Here both modules are named platform, and the error is in
the second one's Linux variant:

  $ mkdir -p dup/one dup/two
  $ cat > dup/main.va <<'EOF2'
  > const a = @import("./one/platform")
  > const b = @import("./two/platform")
  > fn main(): i32 { return a.value() + b.value() }
  > EOF2
  $ printf 'pub fn value(): i32 { return helper() }\n' > dup/one/platform.va
  $ printf 'fn helper(): i32 { return 1 }\n' > dup/one/platform_linux.va
  $ printf 'pub fn value(): i32 { return helper() }\n' > dup/two/platform.va
  $ printf '// two\n// lines\nfn helper(): i32 { return missing_two }\n' > dup/two/platform_linux.va
  $ ../../src/main.exe check --target x86_64-linux-none dup/main.va >dup.out 2>&1; echo "check=$?"
  check=1
  $ grep -oE 'dup/(one|two)/platform_linux\.va:[0-9]+:[0-9]+' dup.out
  dup/two/platform_linux.va:3:27

Warnings and flow or escape errors found after typechecking also
name the variant file. The unreachable warning and the escape error
below are both reported by the MIR passes, which is why `va check`
runs them:

  $ printf 'pub fn value(): i32 { return helper() }\n' > app/src/platform.va
  $ printf '// linux\nfn helper(): i32 {\n    return 1\n    return 2\n}\n' > app/src/platform_linux.va
  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va 2>&1 | grep -oE 'warning\[W0503\]: unreachable code|platform_linux\.va:[0-9]+:[0-9]+'
  warning[W0503]: unreachable code
  platform_linux.va:4:12
  platform_linux.va:3:5
  $ printf 'pub fn value(): i32 { return i32(helper()[0]) }\n' > app/src/platform.va
  $ printf '// linux\nfn helper(): []u8 {\n    var buf: [4]u8 = [1, 2, 3, 4]\n    return buf[0..2]\n}\n' > app/src/platform_linux.va
  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va >esc.out 2>&1; echo "check=$?"
  check=1
  $ grep -oE 'error\[E0510\]|platform_linux\.va:[0-9]+:[0-9]+' esc.out
  error[E0510]
  platform_linux.va:4:5

An explicitly named entry file is never suffix-filtered, whatever
its name looks like. 15_freestanding.va is a program, not the
freestanding variant of a module called 15, and it still groups
with variants of its whole name:

  $ mkdir -p ch13
  $ printf 'fn main(): i32 { return helper() }\n' > ch13/15_freestanding.va
  $ printf 'fn helper(): i32 { return 7 }\n' > ch13/15_freestanding_linux.va
  $ ../../src/main.exe dump ./ch13/15_freestanding.va >/dev/null; echo "dump=$?"
  dump=0
  $ ../../src/main.exe run ./ch13/15_freestanding.va; echo "run=$?"
  run=7
  $ printf 'fn main(): i32 { return 9 }\n' > prog_windows.va
  $ ../../src/main.exe run prog_windows.va; echo "explicit=$?"
  explicit=9

Import diagnostics render with a caret on the path string, colored
when color is on and plain when it is off:

  $ printf 'const x = @import("./nope")\nfn main(): i32 { return 0 }\n' > imp.va
  $ ../../src/main.exe dump --color always imp.va 2>&1 | sed -n 's/\x1b/E/gp'
  E[1;31merrorE[0m[E[2mE0202E[0m]: unknown import "./nope" from imp.va: no such file, manifest dependency, [alias] target, or stdlib package. Check the path, or declare it in va.toml
    E[2m-->E[0m imp.va:1:19
    E[2m|E[0m
  E[2m1E[0m E[2m|E[0m const x = @import("./nope")
    E[2m|E[0m                   E[1;31m^^^^^^^^E[0m
  $ ../../src/main.exe dump --color never imp.va 2>&1
  error[E0202]: unknown import "./nope" from imp.va: no such file, manifest dependency, [alias] target, or stdlib package. Check the path, or declare it in va.toml
    --> imp.va:1:19
    |
  1 | const x = @import("./nope")
    |                   ^^^^^^^^
  [1]
