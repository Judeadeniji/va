let show name source =
  print_endline (name ^ ":");
  Test_harness.print_mir_errors source

let%expect_test "frame escape" =
  show "return address of local"
    {|fn bad(): *i32 {
    var x: i32 = 1
    return &x
}
|};
  show "return frame slice"
    {|fn bad(): []i32 {
    var buf: [4]i32 = [1, 2, 3, 4]
    return buf[0..2]
}
|};
  show "downward pass ok"
    {|fn read(p: *i32): i32 { return unsafe { *p } }
fn good(): i32 {
    var x: i32 = 1
    return read(&x)
}
|};
  [%expect
    {|
    return address of local:
    E0510: `x` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    return frame slice:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    downward pass ok:
    ok
    |}]

let%expect_test "backdrop escape" =
  show "stack backdrop to spawn"
    {|const backdrop = @import("backdrop")
const thread = @import("thread")
fn bad(): void {
    const bd = backdrop.root().child()
    const handle = thread.spawn(fn(x: i32): i32 { return x }, [bd])
    handle.detach()
}
|};
  show "root backdrop to spawn ok"
    {|const backdrop = @import("backdrop")
const thread = @import("thread")
fn good(): void {
    const bd = backdrop.root()
    const handle = thread.spawn(fn(x: i32): i32 { return x }, [bd])
    handle.detach()
}
|};
  [%expect
    {|
    stack backdrop to spawn:
    E0511: this cancellation scope belongs to the current function call and cannot escape via unscoped thread.spawn capture. Only `thread.scope` children may receive it; for `thread.spawn`, create it with an allocator instead
    root backdrop to spawn ok:
    ok
    |}]

let%expect_test "coercion and alias escape" =
  show "array coercion return"
    {|fn bad(): []i32 { var buf: [4]i32 = [1, 2, 3, 4]
    return buf }
|};
  show "list literal slice return"
    {|fn bad(): []i32 { var a: i32 = 1
    var s: []i32 = [a, 2, 3]
    return s }
|};
  show "struct field coercion return"
    {|struct Box { xs: []i32 }
fn bad(): Box { var buf: [4]i32 = [1, 2, 3, 4]
    return Box { xs: buf } }
|};
  show "pointer alias store"
    {|fn bad(): []i32 {
    var buf: [4]i32 = [1, 2, 3, 4]
    var s: []i32 = [9]
    var p: *[]i32 = &s
    unsafe { *p = buf[0..2] }
    return s
}
|};
  show "spawn alias bypass"
    {|const thread = @import("thread")
fn bad(xs: []i32): void {
    const spawn_fn = thread.spawn
    const handle = spawn_fn(fn(ys: []i32): i32 { return ys[0] }, [xs])
    handle.detach()
}
|};
  show "struct slice to spawn"
    {|const thread = @import("thread")
struct SBox { xs: []i32 }
fn bad(box: SBox): void {
    const handle = thread.spawn(fn(b: SBox): i32 { return b.xs[0] }, [box])
    handle.detach()
}
|};
  show "local coercion ok"
    {|fn good(): i32 { var buf: [4]i32 = [1, 2, 3, 4]
    const s: []i32 = buf
    return s[0] + s[1] }
|};
  [%expect
    {|
    array coercion return:
    E0510: `slice.tmp` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    list literal slice return:
    E0510: `slice.tmp` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    struct field coercion return:
    E0510: `slice.tmp` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    pointer alias store:
    E0510: `slice.tmp` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    spawn alias bypass:
    E0300: `thread.spawn` can only be called directly, for example `thread.spawn(...)`. It cannot be stored in a variable or passed around
    struct slice to spawn:
    E0514: this argument cannot cross to another thread in safe code, because field `xs`: it contains a slice, and a mutable alias of the same storage may be written concurrently (a `[]const` view does not stop that). Copy the data into the child, share it through a synchronized type, or wrap the spawn in `unsafe { ... }` if you have arranged the synchronization yourself
    local coercion ok:
    ok
    |}]
