Spawn argument literals take the spawned function's parameter types:
an i64 parameter receives an i64 literal from the tuple, not the i32
default, and optional, float, and closure parameters work the same.
  $ cat > spawn_args.va <<'EOF'
  > const thread = @import("thread")
  > fn count_chunk(n: i64): i64 {
  >     var s: i64 = 0
  >     var i: i64 = 0
  >     while i < n {
  >         s += i
  >         i += 1
  >     }
  >     return s
  > }
  > fn opt(x: ?i64): i64 { return x.? }
  > fn flt(x: f32): f32 { return x + 1.0 }
  > fn main(): i32 {
  >     const h1 = thread.spawn(count_chunk, [10])
  >     const r1 = h1.join()
  >     if @is_error(r1) { return 1 }
  >     if r1 != 45 { return 2 }
  >     const h2 = thread.spawn(opt, [42])
  >     const r2 = h2.join()
  >     if @is_error(r2) { return 3 }
  >     if r2 != 42 { return 4 }
  >     const h3 = thread.spawn(flt, [41.0])
  >     const r3 = h3.join()
  >     if @is_error(r3) { return 5 }
  >     if r3 != 42.0 { return 6 }
  >     const h4 = thread.spawn(fn(n: i64): i64 { return n }, [42])
  >     const r4 = h4.join()
  >     if @is_error(r4) { return 7 }
  >     return i32(r4)
  > }
  > EOF
  $ ../../src/main.exe run spawn_args.va 2>/dev/null; echo exit=$?
  exit=42
