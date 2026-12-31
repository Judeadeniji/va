Compile-time branch folding compares literal values, not literal
spellings. It used to compare raw text, so a constant 0b1010 folded
as unequal to 10 and the wrong branch ran.

  $ cat > spellings.va <<'EOF'
  > fn main(): i32 {
  >     const a: u64 = 0b1010
  >     if a != 10 { return 1 }
  >     const b: u64 = 0xa
  >     if b != 10 { return 2 }
  >     const c: u64 = 0o12
  >     if c != 10 { return 3 }
  >     const d: u64 = 1_0
  >     if d != 10 { return 4 }
  >     const e: i64 = -0b1010
  >     if e != -10 { return 5 }
  >     const f: f64 = 1.0
  >     if f != 1.00 { return 6 }
  >     const g: char = 'a'
  >     if g != '\x61' { return 7 }
  >     const h: str = "a"
  >     if h != "\x61" { return 8 }
  >     const big: u64 = 0xffffffffffffffff
  >     if big != 18446744073709551615 { return 9 }
  >     if a >= 0b1011 { return 10 }
  >     if a >= 11 { return 11 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run spellings.va; echo "exit=$?"
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> spellings.va:12:14
     |
  12 |     const f: f64 = 1.0
     |              ^^^
  warning[W0017]: comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
     --> spellings.va:13:8
     |
  13 |     if f != 1.00 { return 6 }
     |        ^^^^^^^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> spellings.va:16:14
     |
  16 |     const h: str = "a"
     |              ^^^
  exit=42

Switch folding uses the same normalization for the scrutinee and
the case label.

  $ cat > switch.va <<'EOF'
  > fn main(): i32 {
  >     const a: u64 = 0b1010
  >     switch a {
  >         case 10 { return 42 }
  >         else { return 7 }
  >     }
  > }
  > EOF
  $ ../../src/main.exe run switch.va; echo "exit=$?"
  exit=42

Unequal values still fold unequal.

  $ cat > unequal.va <<'EOF'
  > fn main(): i32 {
  >     const a: u64 = 0b1010
  >     if a == 11 { return 1 }
  >     if a != 0xa { return 2 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run unequal.va; echo "exit=$?"
  exit=42
