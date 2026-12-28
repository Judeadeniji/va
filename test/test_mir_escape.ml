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

let%expect_test "coercion and alias escape" =
  show "array coercion return"
    {|fn bad(): []i32 { var buf: [4]i32 = [1, 2, 3, 4]
    buf }
|};
  show "list literal slice return"
    {|fn bad(): []i32 { var a: i32 = 1
    var s: []i32 = [a, 2, 3]
    s }
|};
  show "struct field coercion return"
    {|struct Box { xs: []i32 }
fn bad(): Box { var buf: [4]i32 = [1, 2, 3, 4]
    Box { xs: buf } }
|};
  show "pointer alias store"
    {|fn bad(): []i32 {
    var buf: [4]i32 = [1, 2, 3, 4]
    var s: []i32 = [9]
    var p: *[]i32 = &s
    unsafe { *p = buf[0..2] }
    s
}
|};
  show "spawn alias bypass"
    {|const thread = @import("thread")
fn bad(xs: []i32): void {
    spawn_fn = thread.spawn
    handle = spawn_fn(fn(ys: []i32): i32 { ys[0] }, [xs])
    handle.detach()
}
|};
  show "struct slice to spawn"
    {|const thread = @import("thread")
struct SBox { xs: []i32 }
fn bad(box: SBox): void {
    handle = thread.spawn(fn(b: SBox): i32 { b.xs[0] }, [box])
    handle.detach()
}
|};
  show "local coercion ok"
    {|fn good(): i32 { var buf: [4]i32 = [1, 2, 3, 4]
    s: []i32 = buf
    s[0] + s[1] }
|};
  [%expect
    {|
    array coercion return:
    E0510: frame reference to `slice.tmp` escapes via return value (D-MEM-14 lexical frame regions)
    list literal slice return:
    E0510: frame reference to `slice.tmp` escapes via return value (D-MEM-14 lexical frame regions)
    struct field coercion return:
    E0510: frame reference to `slice.tmp` escapes via return value (D-MEM-14 lexical frame regions)
    pointer alias store:
    E0510: frame reference to `slice.tmp` escapes via return value (D-MEM-14 lexical frame regions)
    spawn alias bypass:
    E0512: mutable pointer/slice argument cannot be passed to unscoped thread.spawn (D-CON-6)
    struct slice to spawn:
    E0512: mutable pointer/slice argument cannot be passed to unscoped thread.spawn (D-CON-6)
    local coercion ok:
    ok
    |}]
