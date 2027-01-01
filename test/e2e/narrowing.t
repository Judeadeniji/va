Flow narrowing: @is_error, is, null checks, &&/||, bool aliases,
while exit, discriminant literal fields, common union fields, and
user type guards narrow the same way in every check position.

  $ cat > narrow.va <<'EOF'
  > enum(error) E { Bad }
  > fn f(n: i32): i32 | E { if n == 0 { return E.Bad } return n }
  > #[narrows(x, i32)]
  > fn ok(x: i32 | E): bool { return !@is_error(x) }
  > struct A { pub kind: "a", pub x: i32, pub n: i32 }
  > struct B { pub kind: "b", pub y: i32, pub n: i32 }
  > fn main(): i32 {
  >     const v = f(14)
  >     if @is_error(v) { return 1 }
  >     const a = f(1)
  >     if @is_error(a) || a != 1 { return 2 }
  >     const b = f(2)
  >     if @is_error(b) || b != 2 { return 3 }
  >     const c = f(3)
  >     const c_ok = !@is_error(c)
  >     if !c_ok { return 4 }
  >     var d: i32 | E = f(0)
  >     while @is_error(d) { d = f(4) }
  >     const e: ?i32 = 5
  >     if e == null { return 5 }
  >     const g: i32 | str = 6
  >     if !(g is i32) { return 6 }
  >     const h = f(7)
  >     if !ok(h) { return 7 }
  >     const shape: A | B = B { kind: "b", y: 8, n: 100 }
  >     var total = v + a + b + c + d + e + g + h + shape.n - 100
  >     if shape.kind == "b" { total = total + shape.y - 8 }
  >     return total
  > }
  > EOF
  $ ../../src/main.exe run narrow.va; echo "exit=$?"
  exit=42

A bool alias stops narrowing once the checked place is assigned.

  $ cat > alias_dead.va <<'EOF'
  > enum(error) E { Bad }
  > fn f(n: i32): i32 | E { if n == 0 { return E.Bad } return n }
  > fn main(): i32 {
  >     var v: i32 | E = f(42)
  >     const ok = !@is_error(v)
  >     v = f(0)
  >     if ok { return v }
  >     return 1
  > }
  > EOF
  $ ../../src/main.exe check alias_dead.va 2>&1 | head -1
  error[E0300]: return value: expected i32, found (i32 | E). These are different types and VA does not convert between them automatically

A field only some union members have is not readable on the union.

  $ cat > not_common.va <<'EOF'
  > struct A { pub kind: "a", pub x: i32 }
  > struct B { pub kind: "b", pub y: i32 }
  > fn main(): i32 {
  >     const v: A | B = A { kind: "a", x: 42 }
  >     return v.x
  > }
  > EOF
  $ ../../src/main.exe check not_common.va 2>&1 | head -1
  error[E0203]: type (A | B) has no field `x`. A field is readable on a union only when every member has it; narrow first with `is`, a discriminant check, or `switch`

Unwrap and propagate on an already-narrowed place are the identity:
the check extracted the payload, so `.?` and `?` must not unwrap the
scalar a second time.

  $ cat > narrow_unwrap.va <<'EOF'
  > enum(error) E { Bad }
  > fn f(n: i32): i32 | E { if n == 0 { return E.Bad } return n }
  > fn checked(a: i64): ?i64 { if a < 0 { return null } return a }
  > struct H { pub u: ?i64 }
  > fn g(): i32 | E {
  >     const v = f(10)
  >     if @is_error(v) { return E.Bad }
  >     return v?
  > }
  > fn main(): i32 {
  >     const r = checked(20)
  >     if r == null { return 1 }
  >     const h = H { u: 2 }
  >     if h.u == null { return 2 }
  >     const total = r.? + h.u.?
  >     if total != 22 { return 3 }
  >     const s = g()
  >     if @is_error(s) { return 4 }
  >     const nested: ??i64 = checked(-1)
  >     if nested == null || nested.? != null { return 5 }
  >     return i32(total) + s + i32(checked(10).?)
  > }
  > EOF
  $ ../../src/main.exe run narrow_unwrap.va; echo "exit=$?"
  exit=42

Panic, unreachable, assert, and else-if fallthrough narrow too: any
branch that cannot fall through proves the other side, and past an
assert its condition holds. debug_assert does not narrow, because it
may be compiled out.

  $ cat > narrow_diverge.va <<'EOF'
  > enum(error) E { Bad }
  > fn f(n: i32): i32 | E { if n == 0 { return E.Bad }
  >     return n }
  > #[narrows(x, i32)]
  > fn ok(x: i32 | E): bool { return !@is_error(x) }
  > fn main(): i32 {
  >     const a = f(10)
  >     if @is_error(a) { panic("bad") }
  >     const b = f(10)
  >     if @is_error(b) { unreachable }
  >     const c = f(10)
  >     assert(!@is_error(c) && c == 10, "c is present")
  >     const d: ?i32 = 2
  >     assert(d != null, "d is present")
  >     const e = f(5)
  >     assert(ok(e), "e is present")
  >     const g = f(5)
  >     if @is_error(g) { panic("bad") } else if g != 5 { return 1 }
  >     return a + b + c + d + e + g
  > }
  > EOF
  $ ../../src/main.exe run narrow_diverge.va; echo "exit=$?"
  exit=42

  $ cat > narrow_debug_assert.va <<'EOF'
  > fn main(): i32 {
  >     const v: ?i32 = 42
  >     debug_assert(v != null, "present")
  >     return v
  > }
  > EOF
  $ ../../src/main.exe check narrow_debug_assert.va 2>&1 | head -1
  error[E0300]: return value: expected i32, found ?i32. These are different types and VA does not convert between them automatically

Chained checks intersect in either order: ?i32 | E minus null minus
error is i32, and the read peels both layers.

  $ cat > narrow_chain.va <<'EOF'
  > enum(error) E { Bad }
  > fn main(): i32 {
  >     const a: ?i32 | E = 20
  >     if a == null { return 1 }
  >     if @is_error(a) { return 2 }
  >     const b: ?i32 | E = 22
  >     if @is_error(b) { return 3 }
  >     if b == null { return 4 }
  >     return a + b
  > }
  > EOF
  $ ../../src/main.exe run narrow_chain.va; echo "exit=$?"
  exit=42

A redundant check after narrowing is allowed, not an error about the
narrowed type: assert-then-defensive-check is the pattern stdlib
uses, for both @is_error and null, on either side.

  $ cat > narrow_redundant.va <<'EOF'
  > enum(error) E { Bad }
  > fn main(): i32 {
  >     const a: i32 | E = 10
  >     assert(!@is_error(a), "a present")
  >     if @is_error(a) { return 1 }
  >     const b: i32 | E = E.Bad
  >     if !@is_error(b) { return 2 }
  >     if !@is_error(b) { return 3 }
  >     const c: ?i32 = 20
  >     assert(c != null, "c present")
  >     if c == null { return 4 }
  >     if c != null { return a + c + 12 }
  >     return 5
  > }
  > EOF
  $ ../../src/main.exe run narrow_redundant.va; echo "exit=$?"
  exit=42

  $ cat > narrow_redundant_plain.va <<'EOF'
  > fn main(): i32 {
  >     const v: i32 = 1
  >     if @is_error(v) { return 1 }
  >     return v
  > }
  > EOF
  $ ../../src/main.exe check narrow_redundant_plain.va 2>&1 | head -1
  error[E0318]: @is_error on non-error-union type i32

Combined conditions intersect too, and `is` names a member at any
layer: `v is i32` on `?i32 | E` tests success, present, and i32.

  $ cat > narrow_compose.va <<'EOF'
  > enum(error) E { Bad }
  > fn get(n: i32): ?i32 | E {
  >     if n == 0 { return E.Bad }
  >     if n == 1 { return null }
  >     return n
  > }
  > fn main(): i32 {
  >     const a = get(10)
  >     if @is_error(a) || a == null { return 1 }
  >     const b = get(10)
  >     if @is_error(b) || b == null { return 2 }
  >     const c = get(10)
  >     if !(c is i32) { return 3 }
  >     const d = get(0)
  >     if d is i32 { return 4 }
  >     const e = get(1)
  >     if e is i32 { return 5 }
  >     const g = get(0)
  >     const ok = !@is_error(g) && g != null
  >     if ok { return 6 }
  >     return a + b + c + 12
  > }
  > EOF
  $ ../../src/main.exe run narrow_compose.va; echo "exit=$?"
  exit=42

Switch exhaustiveness follows flow: a variant an earlier check or a
diverging arm already ruled out needs no arm again. Assignment puts
the variant back.

  $ cat > narrow_switch.va <<'EOF'
  > enum Color { Red, Green, Blue }
  > fn early(c: Color): i32 {
  >     if c == Color.Red { return 1 }
  >     return switch c { case Color.Green { 10 } case Color.Blue { 2 } }
  > }
  > fn arm(c: Color): i32 {
  >     switch c {
  >         case Color.Red { return 1 }
  >         case Color.Green { return 2 }
  >         case Color.Blue { _ = 0 }
  >     }
  >     return switch c { case Color.Blue { 20 } }
  > }
  > fn other(c: Color): i32 {
  >     if c != .Red {
  >         return switch c { case Color.Green { 10 } case Color.Blue { 2 } }
  >     }
  >     return 1
  > }
  > fn main(): i32 {
  >     return early(Color.Green) + arm(Color.Blue) + other(Color.Green) + 2
  > }
  > EOF
  $ ../../src/main.exe run narrow_switch.va; echo "exit=$?"
  exit=42

  $ cat > narrow_switch_reset.va <<'EOF'
  > enum Color { Red, Green, Blue }
  > fn main(): i32 {
  >     var c = Color.Green
  >     if c == Color.Red { return 1 }
  >     c = Color.Red
  >     return switch c { case Color.Green { 2 } case Color.Blue { 3 } }
  > }
  > EOF
  $ ../../src/main.exe check narrow_switch_reset.va 2>&1 | head -1
  error[E0316]: non-exhaustive switch over Color: missing Red
