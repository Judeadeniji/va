let%expect_test "mir arithmetic and if join" =
  Test_harness.print_mir
    {|fn add(a: i32, b: i32): i32 { a + b * 2 }
fn main(): i32 {
    const x = add(1, 2)
    if x > 0 { x } else { 0 }
}
|};
  [%expect
    {|
    fn add(%v0: i32, %v1: i32): i32 {
    bb0 entry(%v0: i32, %v1: i32):
      alloca %a.0: i32
      store %a.0, %v0
      alloca %b.1: i32
      store %b.1, %v1
      %v2: i32 = load %a.0
      %v3: i32 = load %b.1
      %v4: i32 = const 2
      %v5: i32 = mul.checked %v3, %v4
      %v6: i32 = add.checked %v2, %v5
      return %v6
    }

    fn main(): i32 {
    bb0 entry:
      %v0: (fn (a: i32 b: i32): i32) = fn_ref add
      %v1: i32 = const 1
      %v2: i32 = const 2
      %v3: i32 = call %v0(%v1, %v2)
      alloca %x.0: i32
      store %x.0, %v3
      %v5: i32 = load %x.0
      %v6: i32 = const 0
      %v7: bool = gt %v5, %v6
      branch %v7, bb2(), bb3()
    bb1 if.join(%v4: i32):
      return %v4
    bb2 if.then:
      %v8: i32 = load %x.0
      jump bb1(%v8)
    bb3 if.else:
      %v9: i32 = const 0
      jump bb1(%v9)
    }
    |}]

let%expect_test "mir switch payloads" =
  Test_harness.print_mir
    {|enum Shape { Circle(radius: f64), Empty }
fn score(s: Shape): f64 {
    switch s {
        case Shape.Circle => |radius| { radius }
        case Shape.Empty { 0.0 }
    }
}
|};
  [%expect
    {|
    fn score(%v0: Shape): f64 {
    bb0 entry(%v0: Shape):
      alloca %s.0: Shape
      store %s.0, %v0
      %v1: Shape = load %s.0
      %v3: bool = is_variant %v1, Shape.Circle
      branch %v3, bb2(), bb3()
    bb1 switch.join(%v2: f64):
      return %v2
    bb2 switch.arm:
      alloca %radius.1: f64
      %v4: f64 = extract %v1, radius
      store %radius.1, %v4
      %v5: f64 = load %radius.1
      jump bb1(%v5)
    bb3 switch.next:
      %v6: bool = is_variant %v1, Shape.Empty
      branch %v6, bb4(), bb5()
    bb4 switch.arm:
      %v7: f64 = const 0.0
      jump bb1(%v7)
    bb5 switch.next:
      trap unreachable
    }
    |}]

let%expect_test "mir loops" =
  Test_harness.print_mir
    {|fn sum(xs: []i32): i32 {
    var total: i32 = 0
    for x in xs { total += x }
    var i: i32 = 0
    while i < 3 { i += 1 }
    total + i
}
|};
  [%expect
    {|
    fn sum(%v0: []i32): i32 {
    bb0 entry(%v0: []i32):
      alloca %xs.0: []i32
      store %xs.0, %v0
      %v1: i32 = const 0
      alloca %total.1: i32
      store %total.1, %v1
      %v2: []i32 = load %xs.0
      alloca %for.index.2: usize
      %v3: usize = zero usize
      store %for.index.2, %v3
      jump bb1()
    bb1 for.header:
      %v4: usize = load %for.index.2
      %v5: usize = slice_len %v2
      %v6: bool = lt %v4, %v5
      branch %v6, bb2(), bb4()
    bb2 for.body:
      %v7: *i32 = index_addr %v2, %v4
      %v8: i32 = load_ptr %v7
      alloca %x.3: i32
      store %x.3, %v8
      %v9: i32 = load %total.1
      %v10: i32 = load %x.3
      %v11: i32 = add.checked %v9, %v10
      store %total.1, %v11
      %v12: void = zero void
      jump bb3()
    bb3 for.step:
      %v13: usize = load %for.index.2
      %v14: usize = const 1
      %v15: usize = add.checked %v13, %v14
      store %for.index.2, %v15
      jump bb1()
    bb4 for.exit:
      %v16: i32 = const 0
      alloca %i.4: i32
      store %i.4, %v16
      jump bb5()
    bb5 while.header:
      %v17: i32 = load %i.4
      %v18: i32 = const 3
      %v19: bool = lt %v17, %v18
      branch %v19, bb6(), bb7()
    bb6 while.body:
      %v20: i32 = load %i.4
      %v21: i32 = const 1
      %v22: i32 = add.checked %v20, %v21
      store %i.4, %v22
      %v23: void = zero void
      jump bb5()
    bb7 while.exit:
      %v24: void = zero void
      %v25: i32 = load %total.1
      %v26: i32 = load %i.4
      %v27: i32 = add.checked %v25, %v26
      return %v27
    }
    |}]

let%expect_test "mir defer on return and fallthrough" =
  Test_harness.print_mir
    {|fn cleanup(): void {}
fn work(ok: bool): i32 {
    defer cleanup()
    if ok { return 1 }
    2
}
|};
  [%expect
    {|
    fn cleanup(): void {
    bb0 entry:
      %v0: void = zero void
      return
    }

    fn work(%v0: bool): i32 {
    bb0 entry(%v0: bool):
      alloca %ok.0: bool
      store %ok.0, %v0
      %v1: bool = load %ok.0
      branch %v1, bb2(), bb3()
    bb1 if.join:
      %v6: void = zero void
      %v7: i32 = const 2
      %v9: (fn (): void) = fn_ref cleanup
      %v10: void = call %v9()
      jump bb5(%v7)
    bb2 if.then:
      %v2: i32 = const 1
      %v3: (fn (): void) = fn_ref cleanup
      %v4: void = call %v3()
      return %v2
    bb3 if.else:
      jump bb1()
    bb4 dead:
      %v5: never = zero never
      jump bb1()
    bb5 block.exit(%v8: i32):
      return %v8
    }
    |}]

let%expect_test "mir errdefer and propagate" =
  Test_harness.print_mir
    {|enum(error) FileError { NotFound }
fn cleanup(): void {}
fn load(ok: bool): i32 | FileError { if ok { 7 } else { FileError.NotFound } }
fn work(): i32 | FileError {
    errdefer cleanup()
    const x = load(true)?
    x
}
|};
  [%expect
    {|
    fn cleanup(): void {
    bb0 entry:
      %v0: void = zero void
      return
    }

    fn load(%v0: bool): (i32 | FileError) {
    bb0 entry(%v0: bool):
      alloca %ok.0: bool
      store %ok.0, %v0
      %v2: bool = load %ok.0
      branch %v2, bb2(), bb3()
    bb1 if.join(%v1: (i32 | FileError)):
      return %v1
    bb2 if.then:
      %v3: i32 = const 7
      %v4: (i32 | FileError) = make_error_union %v3, ok
      jump bb1(%v4)
    bb3 if.else:
      %v5: FileError = aggregate variant FileError.NotFound ()
      %v6: (i32 | FileError) = make_error_union %v5, error
      jump bb1(%v6)
    }

    fn work(): (i32 | FileError) {
    bb0 entry:
      %v0: (fn (ok: bool): (i32 | FileError)) = fn_ref load
      %v1: bool = const true
      %v2: (i32 | FileError) = call %v0(%v1)
      %v3: bool = is_error %v2
      branch %v3, bb1(), bb2()
    bb1 propagate.err:
      %v4: (fn (): void) = fn_ref cleanup
      %v5: void = call %v4()
      return %v2
    bb2 propagate.ok:
      %v6: i32 = unwrap_error %v2
      alloca %x.0: i32
      store %x.0, %v6
      %v7: i32 = load %x.0
      %v9: (i32 | FileError) = make_error_union %v7, ok
      %v10: bool = is_error %v9
      branch %v10, bb4(), bb5()
    bb3 block.exit(%v8: i32):
      %v13: (i32 | FileError) = make_error_union %v8, ok
      return %v13
    bb4 block.err:
      %v11: (fn (): void) = fn_ref cleanup
      %v12: void = call %v11()
      jump bb3(%v7)
    bb5 block.ok:
      jump bb3(%v7)
    }
    |}]

let%expect_test "mir optional slice index traps" =
  Test_harness.print_mir
    {|fn first(xs: []i32, maybe: ?i32): i32 {
    const y = maybe.?
    xs[0] + y
}
|};
  [%expect
    {|
    fn first(%v0: []i32, %v1: ?i32): i32 {
    bb0 entry(%v0: []i32, %v1: ?i32):
      alloca %xs.0: []i32
      store %xs.0, %v0
      alloca %maybe.1: ?i32
      store %maybe.1, %v1
      %v2: ?i32 = load %maybe.1
      %v3: i32 = unwrap_optional %v2
      alloca %y.2: i32
      store %y.2, %v3
      %v4: []i32 = load %xs.0
      %v5: usize = const 0
      %v6: usize = slice_len %v4
      bounds_check %v5, %v6
      %v7: *i32 = index_addr %v4, %v5
      %v8: i32 = load_ptr %v7
      %v9: i32 = load %y.2
      %v10: i32 = add.checked %v8, %v9
      return %v10
    }
    |}]
