(* Float hardware intrinsics (decision 0098): IR lowering with no
   fast-math flags, feature-fact availability diagnostics, and
   wrong-type diagnostics. Runtime and comptime agreement live in
   test/e2e/float_intrinsics.t. *)

module Target = Va_base.Target

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec go i =
    i + n <= h && (String.sub haystack i n = needle || go (i + 1))
  in
  go 0

let target arch cpu =
  { (Target.make ~arch ~os:Target.Linux ~abi:Target.Abi_none) with Target.cpu }

let all_ops =
  {|fn ops(x: f64): f64 {
    return @sqrt(x) + @fabs(x) + @ceil(x) + @floor(x) + @trunc(x) +
        @rint(x) + @fma(x, x, x)
}
fn main(): i32 { return 42 }
|}

let%expect_test "float intrinsics lower to llvm intrinsics, no fast-math" =
  let ir =
    Test_harness.llvm_ir_of_string
      ~target:(target Target.X86_64 (Some "x86-64-v3"))
      all_ops
  in
  List.iter
    (fun name ->
      Printf.printf "%s %b\n" name
        (contains ~needle:("call double @llvm." ^ name ^ ".f64") ir))
    [ "sqrt"; "fabs"; "ceil"; "floor"; "trunc"; "roundeven"; "fma" ];
  (* Flag tokens on instruction lines only: the runtime has a
     [ninf:] label, which is not a flag. *)
  let instr_lines =
    String.split_on_char '\n' ir
    |> List.filter (fun line ->
        contains ~needle:"@llvm." line
        || contains ~needle:" fmul " line
        || contains ~needle:" fadd " line)
  in
  List.iter
    (fun flag ->
      Printf.printf "flag %s %b\n" flag
        (List.exists (contains ~needle:(" " ^ flag ^ " ")) instr_lines))
    [ "fast-math"; "contract"; "reassoc"; "nnan"; "ninf"; "nsz"; "arcp"; "afn" ];
  [%expect
    {|
    sqrt true
    fabs true
    ceil true
    floor true
    trunc true
    roundeven true
    fma true
    flag fast-math false
    flag contract false
    flag reassoc false
    flag nnan false
    flag ninf false
    flag nsz false
    flag arcp false
    flag afn false
    |}]

let%expect_test "f32 forms use the f32 intrinsic suffix" =
  let ir =
    Test_harness.llvm_ir_of_string
      ~target:(target Target.Aarch64 None)
      {|fn ops(x: f32): f32 { return @sqrt(x) + @fma(x, x, x) }
fn main(): i32 { return 42 }
|}
  in
  Printf.printf "sqrt.f32 %b fma.f32 %b\n"
    (contains ~needle:"call float @llvm.sqrt.f32" ir)
    (contains ~needle:"call float @llvm.fma.f32" ir);
  [%expect {| sqrt.f32 true fma.f32 true |}]

let errors target source =
  Test_harness.hir_errors ~target source
  |> List.map (fun d ->
      d.Va_base.Diagnostic.code ^ ": " ^ d.Va_base.Diagnostic.message)
  |> List.iter print_endline

let%expect_test "availability diagnostics name the fix" =
  errors
    (target Target.X86_64 None)
    "fn f(a: f64, b: f64, c: f64): f64 { return @fma(a, b, c) }\n\
     fn main(): i32 { return 42 }\n";
  errors
    (target Target.X86_64 None)
    "fn f(x: f64): f64 { return @ceil(x) }\nfn main(): i32 { return 42 }\n";
  errors
    (target Target.Wasm32 None)
    "fn f(a: f64, b: f64, c: f64): f64 { return @fma(a, b, c) }\n\
     fn main(): i32 { return 42 }\n";
  errors
    (target Target.Riscv64 None)
    "fn f(x: f64): f64 { return @sqrt(x) }\nfn main(): i32 { return 42 }\n";
  [%expect
    {|
    E0318: @fma is not available on x86_64-linux-none: this target guarantees no instruction for it, and VA does not link a math library to call instead. Build with `--cpu x86-64-v3` or higher (the binary then requires that CPU), or branch on `builtin.cpu_has_fma` and use a fallback such as `math.fma` on targets without it
    E0318: @ceil is not available on x86_64-linux-none: this target guarantees no instruction for it, and VA does not link a math library to call instead. Build with `--cpu x86-64-v2` or higher (the binary then requires that CPU), or branch on `builtin.cpu_has_fp_round` and use a fallback such as the `math` package function on targets without it
    E0318: @fma is not available on wasm32-linux-none: this target guarantees no instruction for it, and VA does not link a math library to call instead. Base wasm has no scalar fused multiply-add instruction. Branch on `builtin.cpu_has_fma` and use a fallback such as `math.fma` here
    E0318: @sqrt is not available on riscv64-linux-none: this target guarantees no instruction for it, and VA does not link a math library to call instead. VA's riscv64 baseline does not enable the floating-point extensions, so this would need a math library call, and VA does not link one. Branch on the feature fact and use the `math` package function here
    |}]

let%expect_test "feature facts prune the unavailable branch" =
  let source =
    {|const builtin = @import("builtin")
fn fused(a: f64, b: f64, c: f64): f64 {
    if builtin.cpu_has_fma {
        return @fma(a, b, c)
    } else {
        return a * b + c
    }
}
fn rounded(x: f64): f64 {
    if builtin.cpu_has_fp_round {
        return @rint(x)
    } else {
        return x
    }
}
fn main(): i32 { return 42 }
|}
  in
  List.iter
    (fun (label, t) ->
      Printf.printf "%s errors %d\n" label
        (List.length (Test_harness.hir_errors ~target:t source)))
    [
      ("x86_64 baseline", target Target.X86_64 None);
      ("x86_64 v3", target Target.X86_64 (Some "x86-64-v3"));
      ("aarch64", target Target.Aarch64 None);
      ("wasm32", target Target.Wasm32 None);
      ("riscv64", target Target.Riscv64 None);
    ];
  [%expect
    {|
    x86_64 baseline errors 0
    x86_64 v3 errors 0
    aarch64 errors 0
    wasm32 errors 0
    riscv64 errors 0
    |}]

let%expect_test "wrong types are intrinsic errors" =
  errors
    (target Target.Aarch64 None)
    "fn f(x: i32): f64 { return @sqrt(x) }\nfn main(): i32 { return 42 }\n";
  errors
    (target Target.Aarch64 None)
    "fn f(a: f32, b: f64, c: f64): f64 { return @fma(a, b, c) }\n\
     fn main(): i32 { return 42 }\n";
  errors
    (target Target.Aarch64 None)
    "fn f(x: f64): f64 { return @sqrt(x, x) }\nfn main(): i32 { return 42 }\n";
  [%expect
    {|
    E0318: @sqrt takes one f32 or f64 argument, got i32
    E0318: @fma takes three arguments of one type, f32 or f64, got f32, f64, f64
    E0318: @sqrt takes 1 argument(s), got 2
    |}]
