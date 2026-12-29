FFI import declaration and call symbol agree; undefined foreign symbol
is a link error, not invalid LLVM. Float-to-int cast traps on inf.
D-SYS intrinsics rotate/unaligned work.

  $ cat > ffi.va <<'EOF'
  > extern "C" fn va_missing(x: i32): i32
  > fn main(): i32 { return unsafe { va_missing(1) } }
  > EOF
  $ VA_DUMP_LLVM=1 ../../src/main.exe dump ffi.va | grep va_missing
  @__va_str_14 = private unnamed_addr constant [11 x i8] c"va_missing\00"
  declare i32 @va_missing(i32)
    %t1 = insertvalue { ptr, ptr } zeroinitializer, ptr @va_missing, 0
  $ ../../src/main.exe run ffi.va 2>&1 | head -1
  ld.lld: error: undefined symbol: va_missing
  $ cat > floatcast.va <<'EOF'
  > fn main(): i32 {
  >     const x: f64 = 1.0 / 0.0
  >     const y: i32 = @int_cast(x)
  >     return y
  > }
  > EOF
  $ ../../src/main.exe run floatcast.va; echo exit=$?
  thread 0 panicked: float cast out of range at floatcast.va:3:20
  
  stack backtrace:
     0: main
  exit=101
  $ cat > rotate.va <<'EOF'
  > fn main(): i32 {
  >     const x: u32 = @rotate_left(1, 4)
  >     return i32(x)
  > }
  > EOF
  $ ../../src/main.exe run rotate.va; echo exit=$?
  exit=16
  $ cat > range.va <<'EOF'
  > fn main(): i32 {
  >     var total: i32 = 0
  >     for i in 1..5 { total = total + i }
  >     return total + 32
  > }
  > EOF
  $ ../../src/main.exe run range.va; echo exit=$?
  exit=42
  $ cat > defer.va <<'EOF'
  > fn main(): i32 {
  >     var total: i32 = 0
  >     var i: i32 = 0
  >     while i < 3 {
  >         defer { total = total + i }
  >         i = i + 1
  >     }
  >     return total
  > }
  > EOF
  $ ../../src/main.exe run defer.va; echo exit=$?
  exit=3
