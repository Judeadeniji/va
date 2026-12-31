Integer literals with no expected type widen by value (i32, then i64,
then u64) instead of silently truncating to i32. Cast arguments are
the motivating case: the literal is checked with no expected type, so
u64(4294967296) used to emit a sign-extension of a truncated i32.

  $ cat > cast.va <<'EOF'
  > fn main(): i32 {
  >     if u64(4294967296) != 4294967296 { return 1 }
  >     if u64(0x3fb999999999999a) != 0x3fb999999999999a { return 2 }
  >     if u64(18446744073709551615) != 18446744073709551615 { return 3 }
  >     if i64(2147483648) != 2147483648 { return 4 }
  >     if i64(9223372036854775807) != 9223372036854775807 { return 5 }
  >     if i64(-9223372036854775808) != -9223372036854775808 { return 6 }
  >     if u64(4294967296) % 7 != 4 { return 7 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run cast.va; echo "exit=$?"
  exit=42

Cast semantics are unchanged for literals that fit i32: narrowing
keeps the low bits and a negative literal sign-extends.

  $ cat > cast_semantics.va <<'EOF'
  > fn main(): i32 {
  >     if u8(300) != 44 { return 1 }
  >     if u64(-1) != 18446744073709551615 { return 2 }
  >     if i32(4294967296) != 0 { return 3 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run cast_semantics.va; echo "exit=$?"
  exit=42

Bare bindings widen the same way, including the i32 minimum, which
used to panic as a negation overflow.

  $ cat > bare.va <<'EOF'
  > fn main(): i32 {
  >     const x = 4294967296
  >     if u64(x) != 4294967296 { return 1 }
  >     const lo = -2147483648
  >     if lo != -2147483648 { return 2 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run bare.va; echo "exit=$?"
  exit=42

A literal that fits no integer type is a compile error, not a wrap.

  $ cat > too_big.va <<'EOF'
  > fn main(): i32 {
  >     const x = u64(18446744073709551616)
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe check too_big.va 2>&1 | head -1
  error[E0306]: integer literal 18446744073709551616 does not fit in u64
