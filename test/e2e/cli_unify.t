CLI unification: one path rule for fmt/check, lint and fix folded into
check, uniform exit codes. The stupid-user matrix as tests.

  $ mkdir -p pkg/src pkg/fixtures pkg/.hidden pkg/examples/demo
  $ printf 'name = "app"\nversion = "0.1.0"\n[files]\nexclude = ["fixtures/**"]\n' > pkg/va.toml
  $ printf 'const a = @import("src/a")\nfn main():i32{return a.f(1)}\n' > pkg/main.va
  $ printf 'pub fn f(x: i32): i32 {\n    return x + 1\n}\n' > pkg/src/a.va
  $ printf 'fn broken( {\n' > pkg/fixtures/invalid.va
  $ printf 'fn h():i32{return 2}\n' > pkg/.hidden/x.va
  $ printf 'name = "demo"\nversion = "0.1.0"\n' > pkg/examples/demo/va.toml
  $ printf 'fn main():i32{return 3}\n' > pkg/examples/demo/main.va
  $ printf 'ignored.va\n' > pkg/.gitignore
  $ printf 'fn g():i32{return 4}\n' > pkg/ignored.va

Package default from the root and from a subdirectory; fixtures,
ignored files, hidden files, and the nested package are left alone:

  $ (cd pkg && ../../../src/main.exe fmt); echo exit=$?
  fmt: 1 formatted, 1 unchanged, 0 parse errors, 0 read errors
  exit=0
  $ grep -c 'fn main():i32' pkg/main.va pkg/examples/demo/main.va; grep -c 'fn g():i32' pkg/ignored.va
  pkg/main.va:0
  pkg/examples/demo/main.va:1
  1
  $ (cd pkg/src && ../../../../src/main.exe fmt --check); echo exit=$?
  fmt: 0 would change, 2 unchanged, 0 parse errors, 0 read errors
  exit=0
  $ (cd pkg && ../../../src/main.exe check .); echo exit=$?
  check: package, 1 selected, 1 dependencies, 0 errors, 0 warnings
  exit=0

Overlapping paths deduplicate; explicit files always override:

  $ (cd pkg && ../../../src/main.exe fmt . src/a.va src/); echo exit=$?
  fmt: 0 formatted, 2 unchanged, 0 parse errors, 0 read errors
  exit=0
  $ ../../src/main.exe fmt pkg/fixtures/invalid.va 2>/dev/null; echo exit=$?
  exit=1
  $ ../../src/main.exe fmt pkg/.hidden/x.va; echo exit=$?; grep -c 'fn h(): i32' pkg/.hidden/x.va
  exit=0
  1
  $ ../../src/main.exe fmt pkg/examples/demo/; echo exit=$?; grep -c 'fn main(): i32' pkg/examples/demo/main.va
  fmt: 1 formatted, 0 unchanged, 0 parse errors, 0 read errors
  exit=0
  1

Missing paths are the same clean exit-2 error on every command, and
valid paths still process beside invalid ones:

  $ ../../src/main.exe fmt missing.va; echo exit=$?
  error: no such file or directory: missing.va. Check the path, or pass a .va file, a directory, or no path to use the current package
  exit=2
  $ ../../src/main.exe check missing.va; echo exit=$?
  error: no such file or directory: missing.va. Check the path, or pass a .va file, a directory, or no path to use the current package
  exit=2
  $ ../../src/main.exe fmt missing.va pkg/src/a.va; echo exit=$?
  error: no such file or directory: missing.va. Check the path, or pass a .va file, a directory, or no path to use the current package
  fmt: 0 formatted, 1 unchanged, 0 parse errors, 0 read errors
  exit=2
  $ ../../src/main.exe fmt; echo exit=$?
  error: no va.toml found in this directory or any parent, so `va fmt` has no package to select. Pass a path, for example `va fmt main.va`, or create va.toml (see `va init`)
  exit=2

Deleted commands and unknown spellings suggest the new forms, exit 2:

  $ ../../src/main.exe lint . >out.txt 2>&1; echo exit=$?; tail -2 out.txt
  exit=2
  error: unknown command `lint`. Lint findings live behind `va check --lint`
  Try `va help` for the list of commands.
  $ ../../src/main.exe fix pkg/main.va >out.txt 2>&1; echo exit=$?; tail -2 out.txt
  exit=2
  error: unknown command `fix`. Verified fixes live behind `va check --fix`; formatting is `va fmt`
  Try `va help` for the list of commands.
  $ ../../src/main.exe check --bogus >out.txt 2>&1; echo exit=$?; tail -2 out.txt
  exit=2
  error: unknown option --bogus for `va check`
  Try `va help` for the list of commands.
  $ ../../src/main.exe bogus >out.txt 2>&1; echo exit=$?; tail -2 out.txt
  exit=2
  error: unknown command `bogus`
  Try `va help` for the list of commands.
  $ ../../src/main.exe check --check pkg/main.va >out.txt 2>&1; echo exit=$?; tail -2 out.txt
  exit=2
  error: option --check does not apply to `va check`. --check means would-change and belongs to `va fmt`; warnings failing a check is -Werror
  Try `va help` for the list of commands.

Batch fmt continues past parse failures and honors --error-limit:

  $ mkdir batch && printf 'fn ok():i32{return 1}\n' > batch/ok.va && printf 'fn broken( {\n' > batch/bad.va
  $ ../../src/main.exe fmt --error-limit=0 batch 2>/dev/null; echo exit=$?; grep -c 'fn ok(): i32' batch/ok.va; cat batch/bad.va
  exit=1
  1
  fn broken( {
  $ ../../src/main.exe fmt --error-limit=1 batch 2>&1 | tail -1
  fmt: 0 formatted, 1 unchanged, 1 parse errors, 0 read errors; diagnostics truncated by --error-limit (pass --error-limit=0 to show all)

Symlinked directories are not followed and are named in the summary:

  $ mkdir -p linkpkg/real && printf 'name = "l"\nversion = "0.1.0"\n' > linkpkg/va.toml && printf 'fn main(): i32 {\n    return 0\n}\n' > linkpkg/main.va && printf 'fn r():i32{return 1}\n' > linkpkg/real/r.va && ln -s real linkpkg/link
  $ (cd linkpkg && ../../../src/main.exe fmt); echo exit=$?; grep -c 'fn r():i32' linkpkg/real/r.va
  note: skipped symlinked directory $TESTCASE_ROOT/linkpkg/link
  fmt: 1 formatted, 1 unchanged, 0 parse errors, 0 read errors
  exit=0
  0
  [1]

Stdin: fmt pipes, check needs --stdin-path:

  $ printf 'fn f():i32{return 1}\n' | ../../src/main.exe fmt -
  fn f(): i32 {
      return 1
  }
  $ printf 'fn main(): i32 { return 0 }\n' | ../../src/main.exe check -; echo exit=$?
  error: `va check -` needs --stdin-path <PATH> to name the stdin source, for example `va check - --stdin-path main.va`
  exit=2
  $ printf 'fn main(): i32 { return 0 }\n' | (cd pkg && ../../../src/main.exe check - --stdin-path main.va); echo exit=$?
  exit=0

Lint folds into check: guideline warnings need --lint, warnings alone
exit 0, -Werror exits 1, JSON carries the lint family:

  $ printf 'fn main(): i32 { var x = 5\n    return x }\n' > warn.va
  $ ../../src/main.exe check warn.va; echo exit=$?
  exit=0
  $ ../../src/main.exe check --lint warn.va 2>&1 | grep -c 'warning\[W0022\]'; ../../src/main.exe check --lint warn.va >/dev/null 2>&1; echo exit=$?
  1
  exit=0
  $ ../../src/main.exe check --lint -Werror warn.va >/dev/null 2>&1; echo exit=$?
  exit=1
  $ ../../src/main.exe check --lint --json warn.va 2>&1 | grep -o '"lint":"needless_var"'
  "lint":"needless_var"

Cross-module enforced findings resolve through the import graph:

  $ printf 'pub fn f(x: i32): i32 { return i32(x) }\n' > pkg/src/a.va
  $ (cd pkg && ../../../src/main.exe check --lint 2>&1 | grep -c 'W0012'); (cd pkg && ../../../src/main.exe check --lint >/dev/null 2>&1); echo exit=$?
  1
  exit=1
  $ printf 'pub fn f(x: i32): i32 {\n    return x + 1\n}\n' > pkg/src/a.va

Fix folds into check: verified fixes apply, unfixable findings are
named, --dry-run writes nothing:

  $ printf 'fn BadName(): i32 { var x = 5\n    return x }\nfn main(): i32 { return BadName() }\n' > fixme.va
  $ ../../src/main.exe check --fix -Wnaming fixme.va; echo exit=$?; grep -c 'const x' fixme.va
  applied 1 fix in fixme.va
  note: no machine fix applied for W0027 in fixme.va (function `BadName` should be snake_case); fix it by hand
  note: no machine fix applied for W0027 in fixme.va (constant `x` should be SCREAMING_SNAKE_CASE); fix it by hand
  warning[W0027]: function `BadName` should be snake_case
    --> fixme.va:1:4
    |
  1 | fn BadName(): i32 { const x = 5
    |    ^^^^^^^
  warning[W0027]: constant `x` should be SCREAMING_SNAKE_CASE
    --> fixme.va:1:27
    |
  1 | fn BadName(): i32 { const x = 5
    |                           ^
  exit=0
  1
  $ printf 'fn main(): i32 { var x: i64 = 5\n    return i32(x) }\n' > dry.va
  $ ../../src/main.exe check --fix --dry-run dry.va; echo exit=$?; grep -c 'var x' dry.va
  would apply 1 fix in dry.va
  warning[W0022]: `x` is declared with `var` but never changed; use `const` so readers know it stays put
    --> dry.va:1:22
    |
  1 | fn main(): i32 { var x: i64 = 5
    |                      ^
  exit=0
  1

Lint is independently usable: a type error does not hide lint
findings, and --fix applies syntax-safe fixes while naming the
type-dependent fix it withholds:

  $ printf 'fn main(): i32 {\n    var unused_value = 1\n    var bad: i32 = "no"\n    var y = 2\n    y = y\n    return i32(y) + bad\n}\n' > broken.va
  $ ../../src/main.exe check --lint broken.va 2>&1 | grep -oE '\[(W0001|W0009|W0012|E0300)\]' | sort | uniq -c
        1 [E0300]
        1 [W0001]
        1 [W0009]
        1 [W0012]
  $ ../../src/main.exe check --lint broken.va >/dev/null 2>&1; echo exit=$?
  exit=1
  $ cp broken.va brokenfix.va
  $ ../../src/main.exe check --fix brokenfix.va 2>&1 | grep -E 'applied|no machine fix'; grep -c 'y = y' brokenfix.va; grep -c 'i32(y)' brokenfix.va
  applied 2 fixes in brokenfix.va
  applied 1 fix in brokenfix.va
  note: no machine fix applied for W0012 in brokenfix.va (redundant cast: this value already has type `i32`, so the cast does nothing; remove it); fix it by hand
  note: no machine fix applied for W0001 in brokenfix.va (unused variable `unused_value`); fix it by hand
  0
  1
  $ ../../src/main.exe check --fix brokenfix.va >/dev/null 2>&1; echo exit=$?
  exit=1

Lint covers own-package files beyond the entry: an imported helper
with a type error still lints, and an unimported selected file lints
under --lint while plain check stays graph-only. --fix writes the
file each finding belongs to:

  $ mkdir -p pkg2
  $ printf 'name = "app2"\nversion = "0.1.0"\n' > pkg2/va.toml
  $ printf 'const helper = @import("helper")\nfn main(): i32 { return helper.value() }\n' > pkg2/main.va
  $ printf 'pub fn value(): i32 {\n    var unused_value = 1\n    var y = 2\n    y = y\n    var bad: i32 = "no"\n    return y + bad\n}\n' > pkg2/helper.va
  $ printf 'fn scratch(): i32 {\n    var unused_scratch = 1\n    var z = 3\n    z = z\n    return z\n}\n' > pkg2/scratch.va
  $ (cd pkg2 && ../../../src/main.exe check --lint 2>&1 | grep -oE '\[(W0001|W0009|E0300)\]' | sort | uniq -c)
        1 [E0300]
        3 [W0001]
        2 [W0009]
  $ (cd pkg2 && ../../../src/main.exe check 2>&1 | grep -oE '\[(W0001|W0009|E0300)\]' | sort | uniq -c)
        1 [E0300]
        1 [W0001]
        1 [W0009]
  $ (cd pkg2 && ../../../src/main.exe check --fix 2>&1 | grep -c 'applied .* fix.* in .*helper.va'); grep -c 'y = y' pkg2/helper.va; grep -c 'z = z' pkg2/scratch.va
  2
  0
  0
  [1]

Summary statistics count what was printed, in color and JSON too:
enforced lint errors, manifest warnings, and guideline warnings
all land in the totals, never zero beside a page of warnings:

  $ mkdir -p pkg3
  $ printf 'name = "app3"\n[package]\nentry = "main.va"\n' > pkg3/va.toml
  $ printf 'fn main(): i32 {\n    var unused_value = 1\n    var bad: i32 = "no"\n    return bad\n}\n' > pkg3/main.va
  $ (cd pkg3 && ../../../src/main.exe check --lint --color always 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep '^check:'); echo done
  check: package, 1 selected, 0 dependencies, 2 errors, 2 warnings
  done
  $ (cd pkg3 && ../../../src/main.exe check --lint --json 2>&1 | grep '^check:'); echo done
  check: package, 1 selected, 0 dependencies, 2 errors, 2 warnings
  done
  $ printf 'fn f(): i32 {\n    var x = 5\n    return x\n}\nfn main(): i32 { return f() }\n' > pkg3/main.va
  $ printf 'name = "app3"\n' > pkg3/va.toml
  $ (cd pkg3 && ../../../src/main.exe check --lint --color always 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E '^(warning|check:)')
  warning[W0022]: `x` is declared with `var` but never changed; use `const` so readers know it stays put
  check: package, 1 selected, 0 dependencies, 0 errors, 1 warnings

The summary names what was passed: package, folder, several named
files, or a joined form for mixed paths. A literal initializer
pins its type, so it never draws the redundant-annotation warning:

  $ ../../src/main.exe check pkg/src 2>&1 | tail -1
  check: folder, 1 selected, 0 dependencies, 0 errors, 0 warnings
  $ ../../src/main.exe check pkg/main.va pkg/src/a.va 2>&1 | tail -1
  check: file, 2 selected, 0 dependencies, 0 errors, 0 warnings
  $ ../../src/main.exe check pkg/main.va pkg/src 2>&1 | tail -1
  check: file+folder, 2 selected, 0 dependencies, 0 errors, 0 warnings
  $ printf 'fn main(): i32 { var sum: i32 = 0\n    sum = sum + 1\n    return sum }\n' > pin.va
  $ ../../src/main.exe check --lint pin.va 2>&1 | grep -c W0023; true
  0
  $ printf 'fn main(): i32 { var sum: i32 = 0\n    var casted: i32 = i32(sum)\n    return casted }\n' > castpin.va
  $ ../../src/main.exe check --lint castpin.va 2>&1 | grep -c W0023
  1

Editor and CLI parity is per selection. A loose file outside every
package, like a sample under editors/, lints in the editor because
the open file is its own selection; naming the file or its folder
on the CLI reports the same findings, while a package check does
not sweep it in:

  $ mkdir -p samples
  $ printf 'pub fn floor(x: f64): f64 {\n    const t = x\n    if x < 0.0 && t != x { return t - 1.0 }\n    return t\n}\npub fn ceil(x: f64): f64 {\n    const t = x\n    if x > 0.0 && t != x { return t + 1.0 }\n    return t\n}\n' > samples/math.va
  $ ../../src/main.exe check --lint samples/math.va 2>&1 | grep -c W0017
  2
  $ ../../src/main.exe check --lint samples 2>&1 | grep -E 'W0017|check:' | grep -c W0017
  2
  $ ../../src/main.exe check --lint samples 2>&1 | tail -1
  check: folder, 1 selected, 0 dependencies, 0 errors, 2 warnings
  $ mkdir -p pkg4
  $ printf 'name = "app4"\n' > pkg4/va.toml
  $ printf 'fn main(): i32 { return 0 }\n' > pkg4/main.va
  $ (cd pkg4 && ../../../src/main.exe check --lint 2>&1 | grep -c W0017); true
  0
