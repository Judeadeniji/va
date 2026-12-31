  $ printf '/// Adds one.\npub fn inc(x: i32): i32 { return x + 1 }\nfn main(): i32 { return inc(1) }\n' > doc.va
  $ ../../src/main.exe doc doc.va
  <!DOCTYPE html><html><body>
  <h2>fn inc</h2><p>/// Adds one.</p>
  <h2>fn main</h2><p></p>
  </body></html>
  $ ../../src/main.exe --message-format=json doc doc.va
  [{"name":"inc","kind":"fn","doc":"/// Adds one."},{"name":"main","kind":"fn","doc":""}]
  $ printf 'fn main(): i32 { var unused: i32 = 5\n    return 0 }\n' > lint.va
  $ ../../src/main.exe lint lint.va
  lint.va:1: warning[W0001]: unused variable `unused`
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
