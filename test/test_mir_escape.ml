let show name source =
  print_endline (name ^ ":");
  Test_harness.print_mir_errors source

let%expect_test "frame escape" =
  show "return address of local"
    {|fn bad(): *i32 {
    var x: i32 = 1
    &x
}
|};
  show "return frame slice"
    {|fn bad(): []i32 {
    var buf: [4]i32 = [1, 2, 3, 4]
    buf[0..2]
}
|};
  show "downward pass ok"
    {|fn read(p: *i32): i32 { unsafe { *p } }
fn good(): i32 {
    var x: i32 = 1
    read(&x)
}
|};
  [%expect
    {|
    return address of local:
    E0510: frame reference to `x` escapes via return value (D-MEM-14 lexical frame regions)
    return frame slice:
    E0510: frame reference to `buf` escapes via return value (D-MEM-14 lexical frame regions)
    downward pass ok:
    ok
    |}]

let%expect_test "backdrop escape" =
  show "stack backdrop to spawn"
    {|const backdrop = @import("backdrop")
const thread = @import("thread")
fn bad(): void {
    bd = backdrop.root().child()
    handle = thread.spawn(fn(x: i32): i32 { x }, [bd])
    handle.detach()
}
|};
  show "root backdrop to spawn ok"
    {|const backdrop = @import("backdrop")
const thread = @import("thread")
fn good(): void {
    bd = backdrop.root()
    handle = thread.spawn(fn(x: i32): i32 { x }, [bd])
    handle.detach()
}
|};
  [%expect
    {|
    stack backdrop to spawn:
    E0511: stack-linked backdrop.Backdrop escapes via unscoped thread.spawn capture; only thread.scope children may receive it, unscoped thread.spawn requires with_cancel(alloc) (D-CON-15)
    root backdrop to spawn ok:
    ok
    |}]
