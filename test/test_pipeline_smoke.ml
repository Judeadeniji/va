let%expect_test "isolated parse -> hir -> mir -> llvm_ir" =
  let target = Test_harness.default_target in
  let expr = Test_harness.parse_expr_exn "1 + 2" in
  print_endline (Va_syntax.Ast_pp.expr_to_string expr);
  let hir = Test_harness.hir_of_string ~target "fn main() -> int { 42 }" in
  print_endline (Va_hir.Hir_pp.module_to_string hir);
  let mir = Test_harness.mir_of_string ~target "fn main() -> int { 42 }" in
  print_endline (Va_mir.Mir_pp.module_to_string mir);
  let ll = Test_harness.llvm_ir_of_string ~target "fn main() -> int { 42 }" in
  print_endline ll;
  (match Va_codegen.Verify_ub_free.check ll with
  | Ok () -> print_endline "ub-free: yes"
  | Error msg -> print_endline ("ub-free: " ^ msg));
  [%expect
    {|
    <expr>
    <hir-module>

    define void @va_placeholder() {
    entry:
      ret void
    }

    ub-free: yes |}]
