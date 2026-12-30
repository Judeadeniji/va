(* Gate 4: owner-qualified method definitions, compiler-owned backing. *)

let%expect_test "owner-qualified and unsafe definitions parse" =
  Test_harness.print_file
    {|struct Arena { pub n: i32 }
pub fn Arena.reset(self: *Arena): void { return }
pub fn List(T).init(T: type): i32 { return 0 }
pub unsafe fn Arena.raw(self: Arena): *u8 { return unsafe { @ptr_cast(null) } }
|};
  [%expect
    {|
    (struct private Arena (field n (ty-name i32)))
    (fn pub (ty-name Arena).reset (sig (param self (ty-pointer (ty-name Arena))) (ret (ty-name void))) (block (return)))
    (fn pub (ty-applied List (ty-name T)).init (sig (param T (ty-name type)) (ret (ty-name i32))) (block (return (literal 0))))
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
          print_endline (Va_syntax.Ast.fn_symbol_name f.fowner f.fname)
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
  [%expect {| E0201: duplicate declaration of `Arena$reset` |}]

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
pub(package) fn reset_all(self: *Arena): void { self.n = 0
 return }
fn main(): i32 { var a = Arena { n: 1 }
 a.all()
 return a.n }
|};
  [%expect
    {|
    W0003: legacy method definition `reset_all`: methods are now defined owner-qualified, for example                   `pub fn Owner.method(self: Owner)`. Run `va fix` for an                   unambiguous conversion, or convert it manually; it is no                   longer discovered from its name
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
