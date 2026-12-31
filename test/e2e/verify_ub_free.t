verify_ub_free runs on every compilation: the strict scan on the IR
VA emits, and the optimized scan on the IR after opt, in every build
mode. va check is typecheck-only by default and scans only when
VA_VERIFY_UB_FREE=1 opts into codegen. The token-level negative
tests for both scans live in test/test_codegen.ml.

  $ cat > ub.va <<'EOF2'
  > const fmt = @import("fmt")
  > fn main(): void | error {
  >     var total: i64 = 0
  >     var i: i64 = 0
  >     while i < 10 {
  >         total = total + i * i
  >         i = i + 1
  >     }
  >     const x = 1.5
  >     fmt.println("{} {}", [total, x * x + 0.25])?
  > }
  > EOF2
  $ for mode in "" --release-safe --release-fast --release-small; do ../../src/main.exe run $mode ub.va; done
  285 2.5
  285 2.5
  285 2.5
  285 2.5
  $ ../../src/main.exe check ub.va
  $ VA_VERIFY_UB_FREE=1 ../../src/main.exe check ub.va
  $ VA_VERIFY_UB_FREE=1 ../../src/main.exe check --release-fast ub.va
  $ ../../src/main.exe dump --asm --release-fast ub.va > ub.s && grep -q "main" ub.s && echo asm-ok
  asm-ok
