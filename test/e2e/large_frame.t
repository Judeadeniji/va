Large stack frames compile and run in every mode. A 64 KiB stack
array in main and a 256 KiB frame array in a called function once
crashed the LLVM backend at compile time instead of building; this
is the regression proof that both now build and run. Writing both
ends of each array keeps the whole frame live, so the frame cannot
be optimized away.

  $ cat > frame64.va <<'EOF'
  > fn main(): i32 {
  >     var buf: [65536]u8
  >     buf[0] = 20
  >     buf[65535] = 22
  >     return i32(buf[0]) + i32(buf[65535])
  > }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode frame64.va; echo "64KiB $mode exit=$?"; done
  64KiB debug exit=42
  64KiB release-safe exit=42
  64KiB release-fast exit=42
  64KiB release-small exit=42

  $ cat > frame256.va <<'EOF'
  > fn big(): i32 {
  >     var buf: [262144]u8
  >     buf[0] = 20
  >     buf[262143] = 22
  >     return i32(buf[0]) + i32(buf[262143])
  > }
  > fn main(): i32 { return big() }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode frame256.va; echo "256KiB $mode exit=$?"; done
  256KiB debug exit=42
  256KiB release-safe exit=42
  256KiB release-fast exit=42
  256KiB release-small exit=42
