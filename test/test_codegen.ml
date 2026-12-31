(* Phase 4 LLVM lowering tests: feature checks on emitted .ll plus the
   UB-free scan on every module (D-CMP-3). End-to-end exit-code checks
   live in test/e2e/phase4.t. *)

let contains ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  let rec go i =
    i + nlen <= hlen && (String.sub haystack i nlen = needle || go (i + 1))
  in
  go 0

let check name source needles =
  let ll =
    Test_harness.llvm_ir_of_string ~target:Test_harness.default_target source
  in
  let ub_free =
    match Va_codegen.check_llvm_ir ll with Ok () -> true | Error _ -> false
  in
  Printf.printf "%s ub_free=%b" name ub_free;
  List.iter
    (fun needle -> Printf.printf " [%s]=%b" needle (contains ~needle ll))
    needles;
  print_newline ()

let%expect_test "codegen checked arithmetic and panic runtime" =
  check "overflow" "fn main(): i32 { var x: i32 = 2147483647\n return x + 1 }"
    [
      "llvm.sadd.with.overflow.i32";
      "@__va_panic_set";
      "@__va_panic_print_exit";
      "thread 0 panicked: ";
      "i32 101";
    ];
  [%expect
    {| overflow ub_free=true [llvm.sadd.with.overflow.i32]=true [@__va_panic_set]=true [@__va_panic_print_exit]=true [thread 0 panicked: ]=true [i32 101]=true |}]

let%expect_test "codegen slices structs enums error unions" =
  check "slice"
    "fn main(): i32 { var xs: [3]i32 = [10, 20, 30]\n\
    \ var s: []i32 = xs[0..3]\n\
     return  s[1] }"
    [ "{ ptr, i64 }"; "index out of bounds" ];
  check "enum"
    {|enum Shape { Circle(radius: i32), Empty }
fn area(s: Shape): i32 {
 return switch s {
  case Shape.Circle => |radius| { radius * 2 }
  case Shape.Empty { 0 }
 }
}
fn main(): i32 { return area(Shape.Circle(radius: 3)) }|}
    [ "{ i32, [4 x i8] }"; "define i32 @va.area" ];
  check "error-union"
    {|enum(error) FileError { NotFound, Denied }
fn read_it(): i32 | FileError { return FileError.NotFound }
fn work(): i32 | FileError { var v = read_it()?
 return v }
fn main(): i32 { return 42 }|}
    [ "{ i32, i32 }"; "define { i32, i32 } @va.work" ];
  [%expect
    {|
    slice ub_free=true [{ ptr, i64 }]=true [index out of bounds]=true
    enum ub_free=true [{ i32, [4 x i8] }]=true [define i32 @va.area]=true
    error-union ub_free=true [{ i32, i32 }]=true [define { i32, i32 } @va.work]=true
    |}]

let%expect_test "codegen defer panic unwind and extern thunk" =
  check "defer-panic"
    {|var log: i32 = 0
fn mark(n: i32): void { unsafe { log = log * 10 + n } }
fn boom(): i32 {
 defer mark(1)
 defer mark(2)
 return panic("deep")
}
fn main(): i32 { return boom() }|}
    [ "@va.boom"; "@__va_panic_flag" ];
  check "extern"
    {|extern "C" fn va_add(a: i32, b: i32): i32 { return a + b }
fn main(): i32 { return unsafe { va_add(20, 22) } - 42 }|}
    [ "define i32 @va_add(i32 %a0, i32 %a1)"; "@va.impl.va_add" ];
  [%expect
    {|
    defer-panic ub_free=true [@va.boom]=true [@__va_panic_flag]=true
    extern ub_free=true [define i32 @va_add(i32 %a0, i32 %a1)]=true [@va.impl.va_add]=true
    |}]

let%expect_test "codegen release-fast still bounds checks" =
  let target =
    { Test_harness.default_target with optimize = Va_base.Target.Release_fast }
  in
  let ll =
    Test_harness.llvm_ir_of_string ~target
      "fn main(): i32 { var xs: [3]i32 = [10, 20, 30]\n return xs[5] }"
  in
  Printf.printf "bounds=%b ub_free=%b\n"
    (contains ~needle:"index out of bounds" ll)
    (match Va_codegen.check_llvm_ir ll with Ok () -> true | Error _ -> false);
  [%expect {| bounds=true ub_free=true |}]

let%expect_test "codegen C ABI classification" =
  check "abi"
    {|struct Pair { a: i32, b: i32 }
struct Big { a: i64, b: i64, c: i64 }
extern "c" fn take_pair(p: Pair): i32
extern "c" fn make_big(): Big
extern "c" fn take_big(b: Big): i32
extern "c" fn small(x: i8, flag: bool): i8
extern "c" fn puts(s: [*:0]u8): i32
fn main(): i32 {
    return unsafe { take_pair(Pair { a: 1, b: 2 }) + take_big(make_big()) + i32(small(1, true)) + puts("hi") }
}|}
    [
      "declare i32 @take_pair(i64)";
      "declare void @make_big(ptr sret({ i64, i64, i64 }))";
      "declare i32 @take_big(ptr byval({ i64, i64, i64 }))";
      "declare signext i8 @small(i8 signext, i8 zeroext)";
      "declare i32 @puts(ptr)";
    ];
  check "abi-thunk"
    {|struct Pair { a: i32, b: i32 }
extern "C" fn va_pair(p: Pair): Pair { return Pair { a: p.b, b: p.a } }
fn main(): i32 { return unsafe { va_pair(Pair { a: 1, b: 2 }).a } }|}
    [ "define i64 @va_pair(i64" ];
  [%expect
    {|
    abi ub_free=true [declare i32 @take_pair(i64)]=true [declare void @make_big(ptr sret({ i64, i64, i64 }))]=true [declare i32 @take_big(ptr byval({ i64, i64, i64 }))]=true [declare signext i8 @small(i8 signext, i8 zeroext)]=true [declare i32 @puts(ptr)]=true
    abi-thunk ub_free=true [define i64 @va_pair(i64]=true
    |}]

let fn_body ll symbol =
  let marker = "define i64 @" ^ symbol ^ "(" in
  let mlen = String.length marker and llen = String.length ll in
  let rec find i =
    if i + mlen > llen then ""
    else if String.sub ll i mlen = marker then
      let rec stop j =
        if j + 2 > llen then String.sub ll i (llen - i)
        else if String.sub ll j 2 = "\n}" then String.sub ll i (j - i)
        else stop (j + 1)
      in
      stop i
    else find (i + 1)
  in
  find 0

(* step uses explicit +% so it cannot panic and its frame is elided
   even in release-fast; fib uses plain arithmetic, which is checked
   in every mode, so it keeps its panic frame and flag. *)
let%expect_test "codegen direct calls and no-panic frame elision" =
  let target =
    { Test_harness.default_target with optimize = Va_base.Target.Release_fast }
  in
  let ll =
    Test_harness.llvm_ir_of_string ~target
      {|fn step(x: u64, i: u64): u64 { return (x ^ (x << 13)) +% i }
fn fib(n: i64): i64 { if n < 2 { return n } return fib(n - 1) + fib(n - 2) }
fn boom(): i64 { panic("deep") }
fn main(): i32 { return i32(step(1, 2)) + i32(fib(10)) }|}
  in
  let step = fn_body ll "va.step" in
  let fib = fn_body ll "va.fib" in
  let boom = fn_body ll "va.boom" in
  Printf.printf
    "step_frame=%b fib_frame=%b fib_flag=%b fib_direct=%b boom_frame=%b\n"
    (contains ~needle:"__va_frame_push" step)
    (contains ~needle:"__va_frame_push" fib)
    (contains ~needle:"__va_panic_flag" fib)
    (contains ~needle:"call i64 (i64) @va.fib" fib)
    (contains ~needle:"__va_frame_push" boom);
  [%expect
    {| step_frame=false fib_frame=true fib_flag=true fib_direct=true boom_frame=true |}]

(* Panic edges carry cold branch weights and panic reporting is cold,
   but the hot frame push/pop machinery never is. *)
let%expect_test "codegen cold panic paths" =
  let ll =
    Test_harness.llvm_ir_of_string ~target:Test_harness.default_target
      "fn fib(n: i64): i64 { if n < 2 { return n } return fib(n - 1) + fib(n - \
       2) }\n\
       fn main(): i32 { return i32(fib(10)) }"
  in
  Printf.printf
    "weights=%b prof=%b panic_set_cold=%b print_exit_cold=%b \
     frame_push_cold=%b frame_pop_cold=%b\n"
    (contains ~needle:"!\"branch_weights\", i32 1, i32 1000" ll)
    (contains ~needle:", !prof !" ll)
    (contains ~needle:"@__va_panic_set(ptr %msg" ll
    && contains ~needle:") cold {" ll)
    (contains ~needle:"@__va_panic_print_exit() cold noreturn" ll)
    (contains ~needle:"@__va_frame_push(ptr %name, i64 %len) cold" ll)
    (contains ~needle:"@__va_frame_pop() cold" ll);
  [%expect
    {| weights=true prof=true panic_set_cold=true print_exit_cold=true frame_push_cold=false frame_pop_cold=false |}]

(* The before-call panic-flag load is dropped where the flag is
   provably clear on entry, and kept in defer/unwind code and its
   callees, which may be entered with the flag set. *)
let count_occurrences ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  let rec go i acc =
    if i + nlen > hlen then acc
    else if String.sub haystack i nlen = needle then go (i + nlen) (acc + 1)
    else go (i + 1) acc
  in
  go 0 0

let%expect_test "codegen panic flag before-load elision" =
  let ll =
    Test_harness.llvm_ir_of_string ~target:Test_harness.default_target
      {|fn inner(x: i64): i64 { return x + 1 }
fn helper(x: i64): i64 { return inner(x) + 1 }
fn plain(x: i64): i64 { return inner(x) + 1 }
var log: i64 = 0
fn cleanup(): void { unsafe { log = helper(1) } }
fn boom(): i64 {
    defer cleanup()
    return panic("deep")
}
fn main(): i32 { return i32(plain(1) + boom()) }|}
  in
  Printf.printf "plain_flag_loads=%d helper_flag_loads=%d\n"
    (count_occurrences ~needle:"load i32, ptr @__va_panic_flag"
       (fn_body ll "va.plain"))
    (count_occurrences ~needle:"load i32, ptr @__va_panic_flag"
       (fn_body ll "va.helper"));
  [%expect {| plain_flag_loads=1 helper_flag_loads=2 |}]

(* Floating-point contract: a multiply followed by an add stays two
   separately rounded operations. No contract flag, no llvm.fma, and
   the UB-free scan rejects every fast-math flag token by name. *)
let%expect_test "codegen float mul-add stays unfused" =
  check "muladd"
    {|fn f(a: f64, b: f64, c: f64): f64 { return a * b + c }
fn g(a: f32, b: f32, c: f32): f32 { return a * b + c }
fn main(): i32 { if f(1.5, 2.5, 0.25) > f64(g(f32(1.5), f32(2.5), f32(0.25))) { return 0 } return 1 }|}
    [ "fmul double"; "fadd double"; "fmul float"; "fadd float" ];
  let ll =
    Test_harness.llvm_ir_of_string ~target:Test_harness.default_target
      "fn f(a: f64, b: f64, c: f64): f64 { return a * b + c }\n\
       fn main(): i32 { return 0 }"
  in
  Printf.printf "fma_intrinsic=%b contract=%b\n"
    (contains ~needle:"llvm.fma" ll)
    (contains ~needle:"contract" ll);
  List.iter
    (fun tok ->
      let bad = Printf.sprintf "%%1 = fadd %s double %%a, %%b" tok in
      Printf.printf "%s_rejected=%b " tok
        (match Va_codegen.check_llvm_ir bad with
        | Error _ -> true
        | Ok () -> false))
    [ "fast"; "contract"; "reassoc"; "nnan"; "ninf"; "nsz"; "arcp"; "afn" ];
  print_newline ();
  [%expect
    {|
    muladd ub_free=true [fmul double]=true [fadd double]=true [fmul float]=true [fadd float]=true
    fma_intrinsic=false contract=false
    fast_rejected=true contract_rejected=true reassoc_rejected=true nnan_rejected=true ninf_rejected=true nsz_rejected=true arcp_rejected=true afn_rejected=true
    |}]

(* An f32 literal rounds to binary32 before emission: LLVM spells a
   float constant as the f32 value widened exactly to f64, and
   rejects the parsed decimal's raw f64 pattern in a float slot. *)
let%expect_test "codegen f32 literal constant width" =
  check "f32-literal"
    "fn main(): i32 { const x: f32 = 0.1\n\
    \ const y: f64 = 0.1\n\
    \ if x > 0.0 && y > 0.0 { return 42 }\n\
    \ return 7 }"
    [
      "float 0x3FB99999A0000000";
      "double 0x3FB999999999999A";
      "float 0x3FB999999999999A";
    ];
  [%expect
    {|
    f32-literal ub_free=true [float 0x3FB99999A0000000]=true [double 0x3FB999999999999A]=true [float 0x3FB999999999999A]=false |}]

(* verify_ub_free, both tiers. The strict scan rejects every forbidden
   token in IR VA emits. The optimized scan rejects every token that
   would change observable semantics and poison/undef/unreachable
   outside the refinement idioms opt writes, and accepts the proven
   refinements opt introduces into every real program. *)
let%expect_test "verify_ub_free initial and optimized tiers" =
  let rejected f ir = match f ir with Error _ -> true | Ok () -> false in
  let initial = Va_codegen.check_llvm_ir in
  let optimized = Va_codegen.check_optimized_llvm_ir in
  List.iter
    (fun tok ->
      let ir = Printf.sprintf "%%1 = fadd %s double %%a, %%b" tok in
      Printf.printf "initial %s=%b " tok (rejected initial ir))
    [
      "fast";
      "contract";
      "reassoc";
      "nnan";
      "ninf";
      "nsz";
      "arcp";
      "afn";
      "allow-contract";
      "allow-reassoc";
      "allow-reciprocal";
      "approx-func";
      "unsafe-fp-math";
      "fast-math";
    ];
  print_newline ();
  List.iter
    (fun (name, ir) ->
      Printf.printf "initial %s=%b " name (rejected initial ir))
    [
      ("poison", "store i32 poison, ptr %p");
      ("undef", "ret i32 undef");
      ("nsw", "%1 = add nsw i32 %a, %b");
      ("nuw", "%1 = add nuw i32 %a, %b");
      ("unreachable", "entry:\n  unreachable");
    ];
  print_newline ();
  List.iter
    (fun tok ->
      let ir = Printf.sprintf "%%1 = fadd %s double %%a, %%b" tok in
      Printf.printf "optimized %s=%b " tok (rejected optimized ir))
    [
      "fast";
      "contract";
      "reassoc";
      "nsz";
      "arcp";
      "afn";
      "allow-contract";
      "allow-reassoc";
      "allow-reciprocal";
      "approx-func";
      "unsafe-fp-math";
      "fast-math";
    ];
  print_newline ();
  List.iter
    (fun (name, ir) ->
      Printf.printf "optimized %s=%b " name (rejected optimized ir))
    [
      ("poison-store", "store i32 poison, ptr %p");
      ("undef-ret", "ret i32 undef");
      ("poison-select", "%1 = select i1 %c, i32 poison, i32 0");
      ("unreachable-standalone", "entry:\n  %1 = add i32 %a, %b\n  unreachable");
      ("nsw-refinement", "%1 = add nsw i32 %a, %b");
      ("nuw-refinement", "%1 = add nuw i32 %a, %b");
      ("nnan-refinement", "%1 = fmul nnan double %a, %b");
      ("ninf-refinement", "%1 = fmul ninf double %a, %b");
      ("poison-splat", "%1 = insertelement <2 x i64> poison, i64 %a, i64 0");
      ("poison-aggregate", "%1 = insertvalue { i32, i1 } poison, i32 %a, 0");
      ("poison-dead-arg", "call void @f(i64 poison)");
      ("poison-phi", "%1 = phi i1 [ poison, %bb2 ], [ false, %bb6 ]");
      ( "unreachable-after-call",
        "  call void @__va_exit(i32 101)\n  unreachable" );
      ("unreachable-default", "default.unreachable:\n  unreachable");
      ("answer-slot", "%answer = add i32 %a, %b");
      ("ninf-label", "ninf:\n  ret i32 0");
    ];
  print_newline ();
  [%expect
    {|
    initial fast=true initial contract=true initial reassoc=true initial nnan=true initial ninf=true initial nsz=true initial arcp=true initial afn=true initial allow-contract=true initial allow-reassoc=true initial allow-reciprocal=true initial approx-func=true initial unsafe-fp-math=true initial fast-math=true
    initial poison=true initial undef=true initial nsw=true initial nuw=true initial unreachable=true
    optimized fast=true optimized contract=true optimized reassoc=true optimized nsz=true optimized arcp=true optimized afn=true optimized allow-contract=true optimized allow-reassoc=true optimized allow-reciprocal=true optimized approx-func=true optimized unsafe-fp-math=true optimized fast-math=true
    optimized poison-store=true optimized undef-ret=true optimized poison-select=true optimized unreachable-standalone=true optimized nsw-refinement=false optimized nuw-refinement=false optimized nnan-refinement=false optimized ninf-refinement=false optimized poison-splat=false optimized poison-aggregate=false optimized poison-dead-arg=false optimized poison-phi=false optimized unreachable-after-call=false optimized unreachable-default=false optimized answer-slot=false optimized ninf-label=false
    |}]
