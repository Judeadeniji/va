D-MET-3 intrinsics end to end: type arguments survive HIR/MIR/codegen,
arity and operand misuse are diagnostics, never silent zeroes.

  $ cat > sizes.va <<'EOF'
  > struct P { a: i32, b: i64 }
  > fn main(): i32 {
  >     return i32(@size_of(u8)) + i32(@size_of([4]i32)) + i32(@align_of(i64)) +
  >         i32(@offset_of(P, b)) + 9
  > }
  > EOF
  $ ../../src/main.exe run sizes.va; echo "exit=$?"
  exit=42
  $ cat > info.va <<'EOF'
  > fn main(): i32 {
  >     const info = @type_info(i64)
  >     return i32(info.size) + i32(info.align) + 26
  > }
  > EOF
  $ ../../src/main.exe run info.va; echo "exit=$?"
  exit=42
  $ cat > casts.va <<'EOF'
  > fn main(): i32 {
  >     const x: u8 = @truncate(i32(300))
  >     const y: i32 = @int_cast(x)
  >     const z: u32 = @bit_cast(y)
  >     return i32(z) - 2
  > }
  > EOF
  $ ../../src/main.exe run casts.va; echo "exit=$?"
  exit=42
  $ cat > bits.va <<'EOF'
  > fn main(): i32 {
  >     return @clz(i32(1)) + @ctz(i32(8)) + @pop_count(i32(7)) +
  >         i32(@byte_swap(i16(1)) / 256) + 4
  > }
  > EOF
  $ ../../src/main.exe run bits.va; echo "exit=$?"
  exit=42
  $ cat > volatile.va <<'EOF'
  > fn main(): i32 {
  >     var x: i32 = 0
  >     @volatile_store(&x, 42)
  >     return @volatile_load(&x)
  > }
  > EOF
  $ ../../src/main.exe run volatile.va; echo "exit=$?"
  exit=42
  $ echo 'fn main(): i32 { const x: i32 = @int_cast(1, 2)
  >     return x }' > arity.va
  $ ../../src/main.exe run arity.va; echo "exit=$?"
  error[E0318]: @int_cast takes 1 argument(s), got 2
    --> arity.va:1:33
    |
  1 | fn main(): i32 { const x: i32 = @int_cast(1, 2)
    |                                 ^^^^^^^^^^^^^^^
  exit=1
  $ echo 'struct P { a: i32 }
  > fn main(): i32 { return i32(@offset_of(P, z)) }' > offset.va
  $ ../../src/main.exe run offset.va; echo "exit=$?"
  error[E0203]: unknown field `z` in P
    --> offset.va:2:43
    |
  2 | fn main(): i32 { return i32(@offset_of(P, z)) }
    |                                           ^
  exit=1
