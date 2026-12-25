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

let%expect_test "target parsing" =
  List.iter
    (fun s ->
      match Va_base.Target.parse s with
      | Some t -> print_endline (s ^ " -> " ^ Va_base.Target.show t)
      | None -> print_endline (s ^ " -> invalid"))
    [ "x86_64-linux"; "aarch64-macos"; "wasm32-freestanding"; "mips-linux"; "x86_64" ];
  [%expect
    {|
    x86_64-linux -> x86_64-linux/debug 64b
    aarch64-macos -> aarch64-macos/debug 64b
    wasm32-freestanding -> wasm32-freestanding/debug 32b
    mips-linux -> invalid
    x86_64 -> invalid |}]
