A literal in an optional or error-union position takes the payload
type. It used to keep its default type (i32 or f64), so an annotated
?u64 binding rejected the literal 5 even though a u64 value is
assignable to ?u64.

  $ cat > binding.va <<'EOF'
  > fn main(): i32 {
  >     const a: ?u64 = 5
  >     if a == null { return 1 }
  >     if a.? != 5 { return 2 }
  >     const b: ?f32 = 0.1
  >     if b == null { return 3 }
  >     const bits: u32 = @bit_cast(b.?)
  >     if bits != 0x3dcccccd { return 4 }
  >     const c: ??u64 = 5
  >     if c == null { return 5 }
  >     if c.?.? != 5 { return 6 }
  >     const d: ?i64 = -9223372036854775808
  >     if d == null { return 7 }
  >     if d.? != -9223372036854775808 { return 8 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run binding.va; echo "exit=$?"
  exit=42

The payload type propagates through arguments, returns, struct
fields, and array elements, and comparisons against an optional
type the literal the same way.

  $ cat > positions.va <<'EOF'
  > struct Box { pub v: ?u64 }
  > fn take(x: ?i64): i32 {
  >     if x == 4294967296 { return 42 }
  >     return 7
  > }
  > fn give(): ?f32 { return 0.1 }
  > fn main(): i32 {
  >     if take(4294967296) != 42 { return 1 }
  >     const g = give()
  >     if g == null { return 2 }
  >     const box = Box { v: 5 }
  >     if box.v == null { return 3 }
  >     if box.v.? != 5 { return 4 }
  >     const xs: [2]?u64 = [5, null]
  >     if xs[0] == null { return 5 }
  >     if xs[1] != null { return 6 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run positions.va; echo "exit=$?"
  exit=42

Error-union payloads behave the same way.

  $ cat > error_union.va <<'EOF'
  > enum(error) E { Bad }
  > fn f(): u64 | E { return 5 }
  > fn main(): i32 {
  >     const v: u64 | E = 5
  >     if @is_error(v) { return 1 }
  >     const w = f()
  >     if @is_error(w) { return 2 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run error_union.va; echo "exit=$?"
  exit=42

Fit checks still apply against the payload type: an out-of-range or
negative literal for an unsigned payload is a compile error.

  $ cat > too_big.va <<'EOF'
  > fn main(): i32 {
  >     const a: ?u8 = 256
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check too_big.va 2>&1 | head -1
  error[E0306]: integer literal 256 does not fit in u8

  $ cat > negative.va <<'EOF'
  > fn main(): i32 {
  >     const a: ?u64 = -5
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check negative.va 2>&1 | head -1
  error[E0306]: integer literal -5 does not fit in u64
