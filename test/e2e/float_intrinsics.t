Float hardware intrinsics (decision 0098): @sqrt, @fabs, @ceil,
@floor, @trunc, @rint, and @fma agree bit for bit between comptime
and runtime, including signed zero, infinity, NaN, and subnormals;
@fabs preserves a NaN payload; @fma rounds once where a written-out
multiply and add round twice. Availability follows the declared
target's feature facts, never a libm call.

  $ cat > ops.va <<'EOF2'
  > const fmt = @import("fmt")
  > comptime const C_SQRT: f64 = @sqrt(2.0)
  > comptime const C_FMA: f64 = @fma(0.1, 0.1, -0.01)
  > comptime const C_RINT: f64 = @rint(2.5)
  > comptime const C_CEIL: f64 = @ceil(-0.5)
  > comptime const C_TINY: f64 = @fma(1.5e-323, 0.5, 0.0)
  > comptime const C_NEGZERO: f64 = @sqrt(-0.0)
  > fn bits(x: f64): u64 { return @bit_cast(x) }
  > fn main(): void | error {
  >     const two = 2.0
  >     const tenth = 0.1
  >     const neg_hundredth = -0.01
  >     const inf = 1.0 / 0.0
  >     const nan = 0.0 / 0.0
  >     const sub: f64 = @bit_cast(u64(1))
  >     const sub3: f64 = @bit_cast(u64(3))
  >     const payload_nan: f64 = @bit_cast(u64(0xfff8000000000001))
  >     fmt.println("sqrt agree {} inf {} nan {} negzero {}", [bits(C_SQRT) == bits(@sqrt(two)), @sqrt(inf) == inf, @sqrt(-1.0) != @sqrt(-1.0) && @sqrt(nan) != @sqrt(nan), bits(C_NEGZERO) == bits(@sqrt(-0.0))])?
  >     fmt.println("fabs payload {} negzero {}", [bits(@fabs(payload_nan)), bits(@fabs(-0.0))])?
  >     fmt.println("round ceil {} floor {} trunc {} rint {} {} {}", [bits(@ceil(-0.5)), bits(@floor(0.5)), bits(@trunc(-0.5)), @rint(2.5), @rint(3.5), bits(@rint(-0.5))])?
  >     fmt.println("comptime ceil {} rint {}", [bits(C_CEIL) == bits(@ceil(-0.5)), bits(C_RINT) == bits(@rint(2.5))])?
  >     fmt.println("fma agree {} fused {} plain {} tiny {} {}", [bits(C_FMA) == bits(@fma(tenth, tenth, neg_hundredth)), bits(@fma(tenth, tenth, neg_hundredth)), bits(tenth * tenth + neg_hundredth), bits(C_TINY), bits(@fma(sub3, 0.5, 0.0))])?
  >     fmt.println("sub sqrt {} fma-zero {}", [bits(@sqrt(sub)) > 0, bits(@fma(sub, 0.5, 0.0))])?
  > }
  > EOF2
  $ ../../src/main.exe run -q --cpu x86-64-v3 ops.va
  sqrt agree true inf true nan true negzero true
  fabs payload 9221120237041090561 negzero 0
  round ceil 9223372036854775808 floor 0 trunc 9223372036854775808 rint 2 4 9223372036854775808
  comptime ceil true rint true
  fma agree true fused 4337146585142882468 plain 4341470040785158144 tiny 2 2
  sub sqrt true fma-zero 0

The same program in release modes, bit-identical:

  $ ../../src/main.exe run -q --cpu x86-64-v3 --release-fast ops.va
  sqrt agree true inf true nan true negzero true
  fabs payload 9221120237041090561 negzero 0
  round ceil 9223372036854775808 floor 0 trunc 9223372036854775808 rint 2 4 9223372036854775808
  comptime ceil true rint true
  fma agree true fused 4337146585142882468 plain 4341470040785158144 tiny 2 2
  sub sqrt true fma-zero 0

Baseline x86_64 has @sqrt and @fabs (sqrtsd, no FMA anywhere), and
@fma is a compile error naming the fix, not a libcall:

  $ cat > base.va <<'EOF2'
  > fn root(x: f64): f64 { return @sqrt(x) + @fabs(x) }
  > fn main(): i32 {
  >     const x = 2.0
  >     if root(x) > 0.0 { return 42 }
  >     return 1
  > }
  > EOF2
  $ ../../src/main.exe dump --asm base.va 2>/dev/null | grep -ac 'sqrtsd'
  1
  $ ../../src/main.exe dump --asm base.va 2>/dev/null | grep -ac 'vfmadd' || true
  0
  $ cat > bad.va <<'EOF2'
  > fn fused(a: f64, b: f64, c: f64): f64 { return @fma(a, b, c) }
  > fn main(): i32 { return 42 }
  > EOF2
  $ ../../src/main.exe check bad.va 2>&1 | head -1
  error[E0318]: @fma is not available on x86_64-linux-none: this target guarantees no instruction for it, and VA does not link a math library to call instead. Build with `--cpu x86-64-v3` or higher (the binary then requires that CPU), or branch on `builtin.cpu_has_fma` and use a fallback such as `math.fma` on targets without it

At x86-64-v3 the instructions are vfmadd, roundsd, and vsqrtsd; on
aarch64 they are fmadd, frint, and fsqrt; on wasm32 the base
f64.sqrt/abs/ceil/floor/trunc/nearest instructions:

  $ cat > probe.va <<'EOF2'
  > fn do_sqrt(x: f64): f64 { return @sqrt(x) }
  > fn do_ceil(x: f64): f64 { return @ceil(x) }
  > fn do_rint(x: f64): f64 { return @rint(x) }
  > fn do_fma(a: f64, b: f64, c: f64): f64 { return @fma(a, b, c) }
  > fn main(): i32 {
  >     const x = 2.0
  >     if do_sqrt(x) + do_ceil(x) + do_rint(x) + do_fma(x, x, x) > 0.0 { return 42 }
  >     return 1
  > }
  > EOF2
  $ ../../src/main.exe dump --asm --cpu x86-64-v3 probe.va 2>/dev/null | grep -aoE 'vfmadd213sd|roundsd|vsqrtsd' | sort | uniq -c
        2 roundsd
        1 vfmadd213sd
        1 vsqrtsd
  $ ../../src/main.exe dump --asm --target aarch64-linux probe.va 2>/dev/null | grep -aoE 'fmadd|frintn|frintp|fsqrt' | sort | uniq -c
        1 fmadd
        1 frintn
        1 frintp
        1 fsqrt
  $ cat > wasm.va <<'EOF2'
  > fn ops(x: f64): f64 { return @sqrt(x) + @fabs(x) + @ceil(x) + @floor(x) + @trunc(x) + @rint(x) }
  > fn main(): i32 {
  >     const x = 2.0
  >     if ops(x) > 0.0 { return 42 }
  >     return 1
  > }
  > EOF2
  $ ../../src/main.exe dump --asm --target wasm32-wasi wasm.va 2>/dev/null | grep -aoE 'f64\.(sqrt|abs|ceil|floor|trunc|nearest)' | sort | uniq -c
        1 f64.abs
        1 f64.ceil
        1 f64.floor
        1 f64.nearest
        1 f64.sqrt
        1 f64.trunc

The portable branch shape is if/else on the feature fact: no
redundant-else warning on targets without the instruction, and no
unreachable fallback on targets with it:

  $ cat > branch.va <<'EOF2'
  > const builtin = @import("builtin")
  > fn fused(a: f64, b: f64, c: f64): f64 {
  >     if builtin.cpu_has_fma {
  >         return @fma(a, b, c)
  >     } else {
  >         return a * b + c
  >     }
  > }
  > fn main(): i32 {
  >     if fused(1.5, 2.0, 0.25) > 0.0 { return 42 }
  >     return 1
  > }
  > EOF2
  $ ../../src/main.exe check branch.va 2>&1 | grep -ac 'W0020' || true
  0
  $ ../../src/main.exe check --target aarch64-linux branch.va 2>&1 | grep -ac 'E0503' || true
  0
