let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "spread call misuse" =
  show "mixed rest and spread"
    {|fn total(...xs: i32): i32 { return i32(xs.len) }
fn bad(): i32 {
    const arr = [1, 2, 3]
    return total(10, ...arr)
}
|};
  show "double spread"
    {|fn total(...xs: i32): i32 { return i32(xs.len) }
fn bad(): i32 {
    const arr = [1, 2, 3]
    return total(...arr, ...arr)
}
|};
  show "spread non-slice"
    {|fn total(...xs: i32): i32 { return i32(xs.len) }
fn bad(): i32 { return total(...42) }
|};
  show "spread without rest"
    {|fn plain(a: i32): i32 { return a }
fn bad(): i32 {
    const arr = [1, 2, 3]
    return plain(...arr)
}
|};
  [%expect
    {|
    mixed rest and spread:
    E0302: a spread argument must be the only rest argument. Remove the other rest arguments, or pass every value one by one without the spread
    double spread:
    E0302: only one spread argument is allowed, and it must be the only rest argument. Pass the other values one by one instead
    spread non-slice:
    E0303: cannot spread a value of type i32 into a rest parameter of i32. Spread an array or slice of that element type, or pass values one by one
    spread without rest:
    E0302: spread argument only allowed for a rest parameter
    |}]

let%expect_test "rest parameter must be last" =
  show "rest not last"
    {|fn f(...xs: i32, last: i32): i32 { return last + i32(xs.len) }
fn bad(): i32 { return f(1, 2, 3) }
|};
  show "two rest parameters"
    {|fn f(...xs: i32, ...ys: i32): i32 { return i32(xs.len + ys.len) }
fn bad(): i32 { return f(1, 2) }
|};
  show "closure rest not last"
    {|fn bad(): i32 {
    const f = fn(...xs: i32, last: i32): i32 { return last + i32(xs.len) }
    return f(1, 2, 3)
}
|};
  show "fn type rest not last"
    {|type F = fn(...xs: i32, last: i32): i32
fn bad(f: F): i32 { return f(1, 2) }
|};
  show "extern variadic not last"
    {|extern "c" fn printf(fmt: [*:0]u8, ..., last: i32): i32
fn bad(): i32 { return 0 }
|};
  [%expect {|
    rest not last:
    E0302: rest parameter `...xs` must be the last parameter, because it collects every trailing argument. Move it after the parameters that follow it, or take a slice parameter instead
    two rest parameters:
    E0302: at most one rest parameter is allowed. Combine the trailing values into one `...name: T` parameter
    closure rest not last:
    E0302: rest parameter `...xs` must be the last parameter, because it collects every trailing argument. Move it after the parameters that follow it, or take a slice parameter instead
    fn type rest not last:
    E0302: rest parameter `...xs` must be the last parameter, because it collects every trailing argument. Move it after the parameters that follow it, or take a slice parameter instead
    extern variadic not last:
    E0302: bare `...` must be the last parameter. Move it after every named parameter
    |}]
