let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "spawn argument tuple is checked against the function" =
  show "literal widens to parameter type"
    {|const thread = @import("thread")
fn one(n: i64): i64 { return n }
fn bad(): i32 {
    const h = thread.spawn(one, [2])
    const r = h.join()
    if @is_error(r) { return 1 }
    return i32(r)
}
|};
  show "missing tuple"
    {|const thread = @import("thread")
fn one(n: i64): i64 { return n }
fn bad(): i32 {
    const h = thread.spawn(one)
    const r = h.join()
    if @is_error(r) { return 1 }
    return i32(r)
}
|};
  show "tuple arity mismatch"
    {|const thread = @import("thread")
fn add(a: i64, b: i64): i64 { return a + b }
fn bad(): i32 {
    const h = thread.spawn(add, [1])
    const r = h.join()
    if @is_error(r) { return 1 }
    return i32(r)
}
|};
  show "tuple element type mismatch"
    {|const thread = @import("thread")
fn one(n: i64): i64 { return n }
fn bad(): i32 {
    const h = thread.spawn(one, [true])
    const r = h.join()
    if @is_error(r) { return 1 }
    return i32(r)
}
|};
  show "narrower variable element"
    {|const thread = @import("thread")
fn one(n: i64): i64 { return n }
fn bad(): i32 {
    const x: i32 = 42
    const h = thread.spawn(one, [x])
    const r = h.join()
    if @is_error(r) { return 1 }
    return i32(r)
}
|};
  show "extra argument"
    {|const thread = @import("thread")
fn one(n: i64): i64 { return n }
fn bad(): i32 {
    const h = thread.spawn(one, [2], [3])
    const r = h.join()
    if @is_error(r) { return 1 }
    return i32(r)
}
|};
  [%expect {|
    literal widens to parameter type:
    ok
    missing tuple:
    E0302: the spawned function takes 1 argument(s), so pass them as a tuple: `thread.spawn(f, [args])`
    tuple arity mismatch:
    E0302: the spawned function takes 2 argument(s), but the argument tuple has 1. Match the tuple to the function's parameters
    tuple element type mismatch:
    E0303: spawn argument type mismatch: expected i64, found bool. Convert the value to the parameter type it fills
    narrower variable element:
    E0303: spawn argument type mismatch: expected i64, found i32. Convert the value to the parameter type it fills
    extra argument:
    E0302: thread.spawn takes a function and one argument tuple: `thread.spawn(f, [args])`. Put every argument inside the tuple
    |}]
