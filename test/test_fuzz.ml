(* Deterministic robustness corpus: garbage, truncated, and mutated
   programs must never crash or hang the pipeline; they either compile
   or produce diagnostics. Bounded for the small CI machine. *)

let seeds =
  [
    "fn main(): i32 { return 42 }";
    "fn add(a: i32, b: i32): i32 { return a + b }\n\
     fn main(): i32 { add(40, 2) }";
    "struct P { x: i32, y: i32 }\n\
     fn main(): i32 { var p = P { x: 40, y: 2 }\n\
     return     p.x + p.y }";
    "enum Shape { Rect(w: i32, h: i32), Empty }\n\
     fn main(): i32 { return switch Shape.Rect(w: 40, h: 2) {\n\
    \    case Shape.Rect => |w, h| { w + h }\n\
    \    case Shape.Empty { 0 }\n\
    \    } }";
    "fn main(): i32 { var total: i32 = 0\n\
    \    for i in 0..5 { total = total + i }\n\
     return     total }";
    "enum(error) E { Bad }\n\
     fn f(): i32 | E { return 42 }\n\
     fn main(): i32 { v = f()\n\
     return     if @is_error(v) { 0 } else { v } }";
  ]

let run_pipeline source =
  let target = Test_harness.default_target in
  match Va_hir.lower_module ~target source with
  | Error _ -> ()
  | Ok hir -> (
      match Va_mir.lower_module ~target hir with
      | Error _ -> ()
      | Ok mir -> (
          let ir = Va_codegen.emit_module ~target mir in
          match Va_codegen.check_llvm_ir ir with
          | Ok () -> ()
          | Error msg -> failwith ("fuzz IR failed verify_ub_free: " ^ msg)))

let mutations source =
  let n = String.length source in
  let truncations = List.init 12 (fun i -> String.sub source 0 (n * i / 12)) in
  let deletions =
    List.init 12 (fun i ->
        let pos = n * i / 12 in
        String.sub source 0 pos
        ^ String.sub source (min n (pos + 3)) (max 0 (n - pos - 3)))
  in
  let replacements =
    List.init 12 (fun i ->
        let bytes = Bytes.of_string source in
        let pos = n * i / 12 in
        if pos < n then Bytes.set bytes pos (Char.chr (33 + (i * 7 mod 90)));
        Bytes.to_string bytes)
  in
  truncations @ deletions @ replacements

let%expect_test "fuzz corpus never crashes" =
  let garbage =
    [
      "";
      "fn";
      "fn main(";
      "{{{{";
      "fn main(): i32 { return @@@ }";
      "\x00\x01\x02 binary \xff\xfe";
      "struct S { next: S } fn main(): i32 { var s: S\n    return 42 }";
      String.make 500 'x';
      "fn main(): i32 { return " ^ String.make 200 '(' ^ "42"
      ^ String.make 200 ')' ^ " }";
    ]
  in
  let count = ref 0 in
  List.iter
    (fun source ->
      run_pipeline source;
      incr count)
    garbage;
  List.iter
    (fun seed ->
      List.iter
        (fun source ->
          run_pipeline source;
          incr count)
        (mutations seed))
    seeds;
  Printf.printf "fuzz cases=%d ok\n" !count;
  [%expect {| fuzz cases=225 ok |}]
