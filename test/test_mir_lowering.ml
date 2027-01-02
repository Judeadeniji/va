let%expect_test "mir arithmetic and if join" =
  Test_harness.print_mir
    {|fn add(a: i32, b: i32): i32 { return a + b * 2 }
fn main(): i32 {
    const x = add(1, 2)
    return if x > 0 { x } else { 0 }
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
    return switch s {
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
    return total + i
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
    return 2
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
      %v8: (fn (): void) = fn_ref cleanup
      %v9: void = call %v8()
      return %v7
    bb2 if.then:
      %v2: i32 = const 1
      %v3: (fn (): void) = fn_ref cleanup
      %v4: void = call %v3()
      return %v2
    bb3 if.else:
      jump bb1()
    }
    |}]

let%expect_test "mir errdefer and propagate" =
  Test_harness.print_mir
    {|enum(error) FileError { NotFound }
fn cleanup(): void {}
fn load(ok: bool): i32 | FileError { return if ok { 7 } else { FileError.NotFound } }
fn work(): i32 | FileError {
    errdefer cleanup()
    const x = load(true)?
    return x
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
      %v7: bool = is_error %v1
      branch %v7, bb4(), bb5()
    bb2 if.then:
      %v3: i32 = const 7
      %v4: (i32 | FileError) = make_error_union %v3, ok
      jump bb1(%v4)
    bb3 if.else:
      %v5: FileError = aggregate variant FileError.NotFound ()
      %v6: (i32 | FileError) = make_error_union %v5, error
      jump bb1(%v6)
    bb4 return.err:
      return %v1
    bb5 return.ok:
      return %v1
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
      %v8: (i32 | FileError) = make_error_union %v7, ok
      return %v8
    }
    |}]

let%expect_test "mir optional slice index traps" =
  Test_harness.print_mir
    {|fn first(xs: []i32, maybe: ?i32): i32 {
    const y = maybe.?
    return xs[0] + y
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

let%expect_test "mir defer pointer receiver resolves at exit, reads snapshot" =
  Test_harness.print_mir
    {|pub struct Box {
    pub n: i32
}
pub fn Box.grow(self: *Box): void {
    self.n += 1
    return
}
pub fn Box.deinit(self: *Box): void {
    self.n = 0
    return
}
fn sink(v: i32): void {
    _ = v
    return
}
fn work(): i32 {
    var b = Box { n: 1 }
    defer b.deinit()
    var x = 1
    defer sink(x)
    b.grow()
    x = 2
    return b.n + x
}
|};
  [%expect
    {|
    fn Box$grow(%v0: *Box): void {
    bb0 entry(%v0: *Box):
      alloca %self.0: *Box
      store %self.0, %v0
      %v1: *Box = load %self.0
      %v2: *i32 = field_addr %v1, n
      %v3: i32 = load_ptr %v2
      %v4: i32 = const 1
      %v5: i32 = add.checked %v3, %v4
      store_ptr %v2, %v5
      return
    }

    fn Box$deinit(%v0: *Box): void {
    bb0 entry(%v0: *Box):
      alloca %self.0: *Box
      store %self.0, %v0
      %v1: *Box = load %self.0
      %v2: *i32 = field_addr %v1, n
      %v3: i32 = zero i32
      %v4: i32 = const 0
      store_ptr %v2, %v4
      return
    }

    fn sink(%v0: i32): void {
    bb0 entry(%v0: i32):
      alloca %v.0: i32
      store %v.0, %v0
      %v1: i32 = load %v.0
      return
    }

    fn work(): i32 {
    bb0 entry:
      %v0: i32 = const 1
      %v1: Box = aggregate record Box (%v0)
      alloca %b.0: Box
      store %b.0, %v1
      defer_register b
      %v2: i32 = const 1
      alloca %x.1: i32
      store %x.1, %v2
      alloca %x.defer.2: i32
      %v3: i32 = load %x.1
      store %x.defer.2, %v3
      %v4: *Box = addr_of %b.0
      %v5: (fn (self: *Box): void) = fn_ref Box$grow
      %v6: void = call_method %v5(%v4) unwind bb1
      %v16: i32 = zero i32
      %v17: i32 = const 2
      store %x.1, %v17
      %v18: Box = load %b.0
      %v19: i32 = extract %v18, n
      %v20: i32 = load %x.1
      %v21: i32 = add.checked %v19, %v20 unwind bb1
      defer_cleanup x.defer
      %v22: (fn (v: i32): void) = fn_ref sink
      %v23: i32 = load %x.defer.2
      %v24: void = call %v22(%v23) unwind bb2
      defer_cleanup b
      %v25: *Box = addr_of %b.0
      %v26: (fn (self: *Box): void) = fn_ref Box$deinit
      %v27: void = call_method %v26(%v25)
      return %v21
    bb1 unwind:
      defer_cleanup x.defer
      %v7: (fn (v: i32): void) = fn_ref sink
      %v8: i32 = load %x.defer.2
      %v9: void = call %v7(%v8) unwind bb2
      defer_cleanup b
      %v13: *Box = addr_of %b.0
      %v14: (fn (self: *Box): void) = fn_ref Box$deinit
      %v15: void = call_method %v14(%v13)
      resume_panic
    bb2 unwind:
      defer_cleanup b
      %v10: *Box = addr_of %b.0
      %v11: (fn (self: *Box): void) = fn_ref Box$deinit
      %v12: void = call_method %v11(%v10)
      resume_panic
    }
    |}]

let%expect_test "mir spread call passes array and slice as rest slice" =
  Test_harness.print_mir
    {|fn total(base: i32, ...xs: i32): i32 {
    var s = base
    for x in xs { s += x }
    return s
}
fn main(): i32 {
    const arr = [1, 2, 3]
    const sl: []const i32 = arr[0..3]
    return total(100, ...arr) + total(base: 100, ...sl)
}
|};
  [%expect
    {|
    fn total(%v0: i32, %v1: []const i32): i32 {
    bb0 entry(%v0: i32, %v1: []const i32):
      alloca %base.0: i32
      store %base.0, %v0
      alloca %xs.1: []const i32
      store %xs.1, %v1
      %v2: i32 = load %base.0
      alloca %s.2: i32
      store %s.2, %v2
      %v3: []const i32 = load %xs.1
      alloca %for.index.3: usize
      %v4: usize = zero usize
      store %for.index.3, %v4
      jump bb1()
    bb1 for.header:
      %v5: usize = load %for.index.3
      %v6: usize = slice_len %v3
      %v7: bool = lt %v5, %v6
      branch %v7, bb2(), bb4()
    bb2 for.body:
      %v8: *i32 = index_addr %v3, %v5
      %v9: i32 = load_ptr %v8
      alloca %x.4: i32
      store %x.4, %v9
      %v10: i32 = load %s.2
      %v11: i32 = load %x.4
      %v12: i32 = add.checked %v10, %v11
      store %s.2, %v12
      %v13: void = zero void
      jump bb3()
    bb3 for.step:
      %v14: usize = load %for.index.3
      %v15: usize = const 1
      %v16: usize = add.checked %v14, %v15
      store %for.index.3, %v16
      jump bb1()
    bb4 for.exit:
      %v17: i32 = load %s.2
      return %v17
    }

    fn main(): i32 {
    bb0 entry:
      %v0: i32 = const 1
      %v1: i32 = const 2
      %v2: i32 = const 3
      %v3: [3]i32 = aggregate array (%v0, %v1, %v2)
      alloca %arr.0: [3]i32
      store %arr.0, %v3
      %v4: *[3]i32 = addr_of %arr.0
      %v5: usize = const 3
      %v6: i32 = const 0
      %v7: i32 = const 3
      %v8: usize = const 1
      %v9: usize = add %v5, %v8
      bounds_check %v7, %v9
      %v10: usize = const 1
      %v11: usize = add %v7, %v10
      bounds_check %v6, %v11
      %v12: usize = sub %v7, %v6
      %v13: []const i32 = make_slice %v4, %v6, %v12
      alloca %sl.1: []const i32
      store %sl.1, %v13
      %v14: (fn (base: i32 ...xs: []const i32): i32) = fn_ref total
      %v15: i32 = const 100
      %v16: [3]i32 = load %arr.0
      %v17: usize = const 3
      %v18: usize = const 0
      alloca %slice.tmp.2: [3]i32
      store %slice.tmp.2, %v16
      %v19: *[3]i32 = addr_of %slice.tmp.2
      %v20: []const i32 = make_slice %v19, %v18, %v17
      %v21: i32 = call %v14(%v15, %v20)
      %v22: (fn (base: i32 ...xs: []const i32): i32) = fn_ref total
      %v23: i32 = const 100
      %v24: []const i32 = load %sl.1
      %v25: i32 = call %v22(%v23, %v24)
      %v26: i32 = add.checked %v21, %v25
      return %v26
    }
    |}]
