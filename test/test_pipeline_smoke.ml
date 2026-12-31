let%expect_test "isolated parse -> hir -> mir -> llvm_ir" =
  let target = Test_harness.default_target in
  let expr = Test_harness.parse_expr_exn "1 + 2" in
  print_endline (Va_syntax.Ast_pp.expr_to_string expr);
  let hir = Test_harness.hir_of_string ~target "fn main(): i32 { return 42 }" in
  print_endline (Va_hir.Hir_pp.module_to_string hir);
  let mir = Test_harness.mir_of_string ~target "fn main(): i32 { return 42 }" in
  print_endline (Va_mir.Mir_pp.module_to_string mir);
  let ll =
    Test_harness.llvm_ir_of_string ~target "fn main(): i32 { return 42 }"
  in
  List.iter
    (fun needle ->
      Printf.printf "ll has %s: %b\n" needle
        (let nlen = String.length needle and hlen = String.length ll in
         let rec go i =
           i + nlen <= hlen && (String.sub ll i nlen = needle || go (i + 1))
         in
         go 0))
    [
      "target triple = \"x86_64-unknown-linux\"";
      "define i32 @main()";
      "ret i32 42";
      "define i32 @__va_main_entry()";
      "define void @_start()";
      "call i32 @__va_main_entry()";
      "i64 231";
    ];
  (match Va_codegen.Verify_ub_free.check ll with
  | Ok () -> print_endline "ub-free: yes"
  | Error msg -> print_endline ("ub-free: " ^ msg));
  [%expect
    {|
    (binary + (literal 1) (literal 2))
    (module main
    (fn main (): i32 (block: void (return (: (literal 42) i32)))))
    fn main(): i32 {
    bb0 entry:
      %v0: i32 = const 42
      return %v0
    }
    ll has target triple = "x86_64-unknown-linux": true
    ll has define i32 @main(): true
    ll has ret i32 42: true
    ll has define i32 @__va_main_entry(): true
    ll has define void @_start(): true
    ll has call i32 @__va_main_entry(): true
    ll has i64 231: true
    ub-free: yes
    |}]

let contains ~needle haystack =
  let nlen = String.length needle and hlen = String.length haystack in
  let rec go i =
    if i + nlen > hlen then false
    else if String.sub haystack i nlen = needle then true
    else go (i + 1)
  in
  go 0

let target arch os =
  { Va_base.Target.default with arch; os; abi = Va_base.Target.default_abi os }

let%expect_test "target-specific entry stubs" =
  let cases =
    [
      ( "linux-x86_64",
        target Va_base.Target.X86_64 Va_base.Target.Linux,
        [
          "target triple = \"x86_64-unknown-linux\"";
          "define void @_start()";
          "\"syscall\"";
          "i64 231";
          "ret i32 42";
        ],
        [ "ExitProcess"; "WinMainCRTStartup" ] );
      ( "macos-aarch64",
        target Va_base.Target.Aarch64 Va_base.Target.Macos,
        [
          "target triple = \"aarch64-apple-macosx\"";
          "define void @_start()";
          "\"svc #0x80\"";
          "i64 1";
        ],
        [ "syscall"; "ExitProcess" ] );
      ( "windows-x86_64",
        target Va_base.Target.X86_64 Va_base.Target.Windows,
        [
          "target triple = \"x86_64-pc-windows\"";
          "define void @va_start()";
          "@ExitProcess";
          "ret i32 42";
        ],
        [ "@_start"; "WinMainCRTStartup" ] );
      ( "windows-x86_64-msvc",
        {
          (target Va_base.Target.X86_64 Va_base.Target.Windows) with
          abi = Va_base.Target.Msvc;
        },
        [
          "target triple = \"x86_64-pc-windows-msvc\"";
          "define void @WinMainCRTStartup()";
          "@ExitProcess";
        ],
        [ "@va_start" ] );
      ( "freestanding-wasm32",
        target Va_base.Target.Wasm32 Va_base.Target.Freestanding,
        [
          "target triple = \"wasm32-unknown-none\"";
          "define void @_start()";
          "call void @llvm.trap()";
        ],
        [ "@ExitProcess" ] );
    ]
  in
  List.iter
    (fun (name, t, expected, forbidden) ->
      let ir =
        Test_harness.llvm_ir_of_string ~target:t "fn main(): i32 { return 42 }"
      in
      let ok = List.for_all (fun needle -> contains ~needle ir) expected in
      let clean =
        List.for_all (fun needle -> not (contains ~needle ir)) forbidden
      in
      let ub_free =
        match Va_codegen.check_llvm_ir ir with
        | Ok () -> true
        | Error _ -> false
      in
      Printf.printf "%s ok=%b forbidden_absent=%b ub_free=%b\n" name ok clean
        ub_free)
    cases;
  [%expect
    {|
    linux-x86_64 ok=true forbidden_absent=true ub_free=true
    macos-aarch64 ok=true forbidden_absent=true ub_free=true
    windows-x86_64 ok=true forbidden_absent=true ub_free=true
    windows-x86_64-msvc ok=true forbidden_absent=true ub_free=true
    freestanding-wasm32 ok=true forbidden_absent=true ub_free=true |}]

let%expect_test "target parsing" =
  List.iter
    (fun s ->
      match Va_base.Target.parse s with
      | Some t -> print_endline (s ^ " -> " ^ Va_base.Target.show t)
      | None -> print_endline (s ^ " -> invalid"))
    [
      "x86_64-linux";
      "x86_64-linux-gnu";
      "x86_64-linux-musl";
      "x86_64-windows";
      "x86_64-windows-none";
      "aarch64-macos";
      "wasm32-wasi";
      "wasm32-freestanding";
      "x86_64-linux-plan9";
      "mips-linux";
      "x86_64";
    ];
  [%expect
    {|
    x86_64-linux -> x86_64-linux-none/debug 64b
    x86_64-linux-gnu -> x86_64-linux-gnu/debug 64b
    x86_64-linux-musl -> x86_64-linux-musl/debug 64b
    x86_64-windows -> x86_64-windows-none/debug 64b
    x86_64-windows-none -> x86_64-windows-none/debug 64b
    aarch64-macos -> aarch64-macos-none/debug 64b
    wasm32-wasi -> wasm32-wasi-none/debug 32b
    wasm32-freestanding -> wasm32-freestanding-none/debug 32b
    x86_64-linux-plan9 -> invalid
    mips-linux -> invalid
    x86_64 -> invalid
    |}]
