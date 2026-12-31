(* Gate 4: owner-qualified method definitions, compiler-owned backing. *)

let%expect_test "owner-qualified and unsafe definitions parse" =
  Test_harness.print_file
    {|struct Arena { pub n: i32 }
pub fn Arena.reset(self: *Arena): void { return }
pub fn List(T: type).init(): i32 { return 0 }
pub unsafe fn Arena.raw(self: Arena): *u8 { return unsafe { @ptr_cast(null) } }
|};
  [%expect
    {|
    (struct private Arena (field n (ty-name i32)))
    (fn pub (ty-name Arena).reset (sig (param self (ty-pointer (ty-name Arena))) (ret (ty-name void))) (block (return)))
    (fn pub List(T: type).init (sig (ret (ty-name i32))) (block (return (literal 0))))
    (fn pub (ty-name Arena).raw unsafe (sig (param self (ty-name Arena)) (ret (ty-pointer (ty-name u8)))) (block (return (unsafe (block (expr-stmt (intrinsic @ptr_cast (null))))))))
    |}]

let%expect_test "backing symbol is unspellable and owner-keyed" =
  let file =
    Test_harness.parse_file_exn
      "pub fn Arena.reset(self: *Arena): void { return }\n\
       pub fn Fixed.reset(self: *Fixed): void { return }\n"
  in
  List.iter
    (fun (item : Va_syntax.Ast.item) ->
      match item.idesc with
      | Va_syntax.Ast.Item_fn f ->
          print_endline
            (Va_syntax.Ast.fn_symbol_name f.fowner f.fowner_binders f.fname)
      | _ -> ())
    file.fitems;
  [%expect {|
    Arena$reset
    Fixed$reset
    |}]

let%expect_test "duplicate owner method is rejected" =
  Test_harness.print_hir_errors
    {|struct Arena { pub n: i32 }
pub fn Arena.reset(self: *Arena): void { return }
pub fn Arena.reset(self: *Arena): void { return }
|};
  [%expect
    {| E0201: `Arena` already has a method `reset`, defined earlier in this module |}]

let%expect_test "same method name on different owners is fine" =
  Test_harness.print_hir_errors
    {|struct Arena { pub n: i32 }
struct Fixed { pub n: i32 }
pub fn Arena.reset(self: *Arena): void { self.n = 0
 return }
pub fn Fixed.reset(self: *Fixed): void { self.n = 0
 return }
fn main(): i32 { var a = Arena { n: 1 }
 var f = Fixed { n: 2 }
 a.reset()
 f.reset()
 return a.n + f.n }
|};
  [%expect {| ok |}]

let%expect_test "legacy prefixed helper does not become a method" =
  Test_harness.print_hir_errors
    {|struct Arena { pub n: i32 }
fn reset_all(self: *Arena): void { self.n = 0
 return }
fn main(): i32 { var a = Arena { n: 1 }
 a.all()
 return a.n }
|};
  [%expect {|
    E0203: type Arena has no field `all`
    |}]

let%expect_test "unsafe method requires unsafe block" =
  Test_harness.print_hir_errors
    {|struct Arena { pub n: i32 }
pub unsafe fn Arena.raw(self: Arena): i32 { return self.n }
fn main(): i32 { const a = Arena { n: 1 }
 return a.raw() }
|};
  [%expect {| E0400: call to unsafe method `raw` requires an unsafe block |}]

let%expect_test "owner head binders parse, nested and partial" =
  Test_harness.print_file
    {|pub fn List(T: type).push(self: *List(T), value: T): void { return }
pub fn Pair(Box(T: type), B: type).m(self: Pair(Box(T), B)): B { return self.second }
pub fn Map(str, V: type).str_init(alloc: i32): i32 { return alloc }
pub fn Box(u8).get(self: Box(u8)): u8 { return self.value }
|};
  [%expect
    {|
    (fn pub List(T: type).push (sig (param self (ty-pointer (ty-applied List (ty-name T)))) (param value (ty-name T)) (ret (ty-name void))) (block (return)))
    (fn pub Pair(Box(T: type), B: type).m (sig (param self (ty-applied Pair (ty-applied Box (ty-name T)) (ty-name B))) (ret (ty-name B))) (block (return (field (name self) second))))
    (fn pub Map(str, V: type).str_init (sig (param alloc (ty-name i32)) (ret (ty-name i32))) (block (return (name alloc))))
    (fn pub (ty-applied Box (ty-name u8)).get (sig (param self (ty-applied Box (ty-name u8))) (ret (ty-name u8))) (block (return (field (name self) value))))
    |}]

let%expect_test "specialization symbol differs from generic" =
  let file =
    Test_harness.parse_file_exn
      "pub fn Box(T: type).get(self: Box(T)): T { return self.value }\n\
       pub fn Box(X: type).get(self: Box(X)): X { return self.value }\n\
       pub fn Box(u8).get(self: Box(u8)): u8 { return self.value }\n"
  in
  List.iter
    (fun (item : Va_syntax.Ast.item) ->
      match item.idesc with
      | Va_syntax.Ast.Item_fn f ->
          print_endline
            (Va_syntax.Ast.fn_symbol_name f.fowner f.fowner_binders f.fname)
      | _ -> ())
    file.fitems;
  [%expect {|
    Box$get
    Box$get
    Box$u8_h07739385$get
    |}]
