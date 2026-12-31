Floating-point contract: compile-time and runtime evaluation agree
bit for bit, a multiply and an add round separately (no FMA fusion),
subnormals are preserved (gradual underflow), and signed zero and
NaN behave as IEEE 754 binary64 says, in every build mode.

  $ cat > fp.va <<'EOF2'
  > const fmt = @import("fmt")
  > const C: f64 = 0.1 * 0.2 + 0.3
  > fn main(): void | error {
  >     var a = 0.1
  >     var b = 0.2
  >     var c = 0.3
  >     const runtime = a * b + c
  >     const cb: u64 = @bit_cast(C)
  >     const rb: u64 = @bit_cast(runtime)
  >     const sub: f64 = @bit_cast(u64(1))
  >     const tiny = sub + sub
  >     const tb: u64 = @bit_cast(tiny)
  >     const neg_zero = -0.0
  >     const nzb: u64 = @bit_cast(neg_zero)
  >     const nan = 0.0 / 0.0
  >     fmt.println("agree {} bits {} sub {} negzero {} nan {}",
  >         [cb == rb, cb, tb, nzb, nan != nan])?
  >     return
  > }
  > EOF2
  $ for mode in "" --release-safe --release-fast --release-small; do ../../src/main.exe run $mode fp.va; done
  agree true bits 4599436227440940155 sub 2 negzero 9223372036854775808 nan true
  agree true bits 4599436227440940155 sub 2 negzero 9223372036854775808 nan true
  agree true bits 4599436227440940155 sub 2 negzero 9223372036854775808 nan true
  agree true bits 4599436227440940155 sub 2 negzero 9223372036854775808 nan true
