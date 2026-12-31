  $ printf '/// Adds one.\npub fn inc(x: i32): i32 { return x + 1 }\nfn main(): i32 { return inc(1) }\n' > doc.va
  $ ../../src/main.exe doc doc.va
  <!DOCTYPE html><html><body>
  <h2>fn inc</h2><p>/// Adds one.</p>
  <h2>fn main</h2><p></p>
  </body></html>
  $ ../../src/main.exe --message-format=json doc doc.va
  [{"name":"inc","kind":"fn","doc":"/// Adds one."},{"name":"main","kind":"fn","doc":""}]
  $ printf 'fn main(): i32 { var unused: i64 = 5\n    return 0 }\n' > lint.va
  $ ../../src/main.exe lint lint.va
  lint.va:1: error[W0001]: unused variable `unused`
  [1]
  $ printf 'fn main(): i32 { var x = 5\n    if x == x { return x }\n    return x }\n' > lint2.va
  $ ../../src/main.exe lint lint2.va
  lint2.va:1: warning[W0022]: `x` is declared with `var` but never changed; use `const` so readers know it stays put
  lint2.va:2: error[W0013]: this compares a value with itself, so it is always true unless the value is NaN; if this is a NaN test write `x != x` or use `math.is_nan(x)`, otherwise fix one side
  [1]
  $ printf '#[allow(unreachable)]\nfn dead(): i32 {\n    return 1\n    return 2\n}\nfn main(): i32 { return dead() }\n' > dead.va
  $ ../../src/main.exe check dead.va; echo $?
  0
  $ ../../src/main.exe lint dead.va; echo $?
  0
  $ ../../src/main.exe lint --check lint2.va > /dev/null; echo $?
  1
  $ ../../src/main.exe check -Wno-self_comparison -Wno-needless_var lint2.va; echo $?
  0
  $ ../../src/main.exe new demo
  created package demo
  next: cd demo && va run
  $ ls demo
  main.va
  src
  va.toml
  $ printf 'const thread = @import("thread")\nfn main(): i32 {\n    const handle = thread.spawn(fn(x: i32): i32 { return x + 1 }, [41])\n    const r = handle.join()\n    return if @is_error(r) { 1 } else { r }\n}\n' > spawn.va
  $ ../../src/main.exe run spawn.va
  [42]
  $ mkdir lintpkg && printf 'name = "app"\nversion = "0.1.0"\n[lint]\nnaming = "warn"\nunused = "deny"\n' > lintpkg/va.toml && printf 'fn BadName(): i32 { var unused_local = 5\n    return 0 }\nfn main(): i32 { return BadName() }\n' > lintpkg/main.va
  $ ../../src/main.exe lint lintpkg/main.va; echo "exit=$?"
  lintpkg/main.va:1: warning[W0027]: function `BadName` should be snake_case
  lintpkg/main.va:1: error[W0001]: unused variable `unused_local`
  exit=1
  $ ../../src/main.exe lint -Wno-naming -Wno-unused lintpkg/main.va; echo "exit=$?"
  exit=0
  $ printf 'fn main(): i32 { var x: i64 = 5\n    var y = i64(x)\n    y = y\n    return i32(y) }\n' > fixable.va
  $ ../../src/main.exe lint --fix fixable.va; echo "exit=$?"; cat fixable.va
  applied 3 lint fixes in fixable.va
  fixable.va:2: warning[W0022]: `y` is declared with `var` but never changed; use `const` so readers know it stays put
  exit=0
  fn main(): i32 { const x: i64 = 5
      var y = x
      
      return i32(y) }
  $ ../../src/main.exe lint --fix fixable.va; echo "exit=$?"; cat fixable.va
  applied 1 lint fix in fixable.va
  exit=0
  fn main(): i32 { const x: i64 = 5
      const y = x
      
      return i32(y) }
  $ ../../src/main.exe lint --json lintpkg/main.va | grep -o '"lint":"[a-z_]*"'
  "lint":"naming"
  "lint":"unused"
