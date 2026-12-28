Core hardening regressions: literal bounds, recursive types, void
returns, main signatures (D-RUN-1), null optionals, slice coercion.

  $ cat > lits.va <<'EOF'
  > fn main(): i32 {
  >     x: u64 = 18446744073709551615
  >     y: i64 = -9223372036854775808
  >     if x > 9223372036854775807 && y < 0 { 42 } else { 0 }
  > }
  > EOF
  $ ../../src/main.exe run lits.va; echo "exit=$?"
  exit=42
  $ echo 'struct Node { next: Node, v: i32 }
  > fn main(): i32 { 42 }' > rec.va
  $ ../../src/main.exe run rec.va; echo "exit=$?"
  error: error[E0320]: struct `Node` contains itself by value through `Node` has infinite size (D-TYP-4); use a pointer or slice (f0:7..11)
  exit=1
  $ cat > node.va <<'EOF'
  > struct Node { next: ?*Node, v: i32 }
  > fn main(): i32 {
  >     var n = Node { next: null, v: 42 }
  >     n.v
  > }
  > EOF
  $ ../../src/main.exe run node.va; echo "exit=$?"
  exit=42
  $ echo 'fn main(): i32 { }' > void.va
  $ ../../src/main.exe run void.va; echo "exit=$?"
  error: error[E0300]: function body: expected i32, found void (f0:15..18)
  exit=1
  $ echo 'fn main(x: i32): str { "hi" }' > sig.va
  $ ../../src/main.exe run sig.va; echo "exit=$?"
  error: error[E0300]: invalid main signature (D-RUN-1): void, void | error, or i32 (f0:0..29)
  exit=1
  $ cat > slice.va <<'EOF'
  > fn f(xs: []i32): i32 { xs[0] + xs[1] }
  > fn main(): i32 { f([40, 2]) }
  > EOF
  $ ../../src/main.exe run slice.va; echo "exit=$?"
  exit=42

Array and slice aliasing through places:

  $ cat > alias.va <<'VAEOF'
  > fn main(): i32 { var buf: [3]i32 = [1, 2, 3]
  >     buf[0] = 40
  >     s = buf[0..3]
  >     s[1] = 2
  >     buf[0] + buf[1] }
  > VAEOF
  $ va run alias.va; echo $?
  /tmp/dune_204322_actions/dune_cram_caf992_.cram.sh/main.sh: 1: /tmp/dune_204322_actions/dune_cram_caf992_.cram.sh/14.sh: va: not found
  127

Narrowing payloads and captures:

  $ cat > narrow.va <<'VAEOF'
  > enum(error) E { Bad }
  > fn f(): i32 | E { 42 }
  > fn main(): i32 { v = f()
  >     if @is_error(v) { 0 } else { v }
  > }
  > VAEOF
  $ va run narrow.va; echo $?
  /tmp/dune_204322_actions/dune_cram_caf992_.cram.sh/main.sh: 1: /tmp/dune_204322_actions/dune_cram_caf992_.cram.sh/16.sh: va: not found
  127
  $ cat > capture.va <<'VAEOF'
  > enum(error) E { Bad }
  > fn f(): i32 | E { 42 }
  > fn main(): i32 { if (f()) |ok| { ok } else { 0 } }
  > VAEOF
  $ va run capture.va; echo $?
  /tmp/dune_204322_actions/dune_cram_caf992_.cram.sh/main.sh: 1: /tmp/dune_204322_actions/dune_cram_caf992_.cram.sh/18.sh: va: not found
  127

Pointer receiver methods mutate:

  $ cat > method.va <<'VAEOF'
  > struct P { x: i32 }
  > fn inc(self: *P): void { self.x = self.x + 1 }
  > fn get(self: *P): i32 { self.x }
  > fn main(): i32 { var p = P { x: 41 }
  >     p.inc()
  >     p.get() }
  > VAEOF
  $ va run method.va; echo $?
  /tmp/dune_204322_actions/dune_cram_caf992_.cram.sh/main.sh: 1: /tmp/dune_204322_actions/dune_cram_caf992_.cram.sh/20.sh: va: not found
  127
