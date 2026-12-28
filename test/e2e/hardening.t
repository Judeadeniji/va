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
