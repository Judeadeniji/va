let show name source =
  print_endline (name ^ ":");
  Test_harness.print_mir_errors source

let%expect_test "must-consume join handle" =
  show "leaked handle"
    {|const thread = @import("thread")
fn bad(): void {
    const handle = thread.spawn(fn(x: i32): i32 { return x }, [42])
}
|};
  show "conditional consume"
    {|const thread = @import("thread")
fn bad(flag: bool): void {
    const handle = thread.spawn(fn(x: i32): i32 { return x }, [42])
    if flag { handle.detach() }
}
|};
  show "joined handle ok"
    {|const thread = @import("thread")
fn good(): i32 | thread.PanicError {
    const handle = thread.spawn(fn(x: i32): i32 { return x }, [42])
    return handle.join()?
}
|};
  show "use after detach"
    {|const thread = @import("thread")
fn bad(): void {
    const handle = thread.spawn(fn(x: i32): i32 { return x }, [42])
    handle.detach()
    handle.detach()
}
|};
  [%expect
    {|
    leaked handle:
    E0501: `call` is never finished on the exit path. Finish this thread.JoinHandle(i32) exactly once, for example with `join()`, `detach()`, or `close()`
    conditional consume:
    E0501: `call` is never finished on the exit path. Finish this thread.JoinHandle(i32) exactly once, for example with `join()`, `detach()`, or `close()`
    joined handle ok:
    ok
    use after detach:
    E0502: `handle` was already finished with, so this thread.JoinHandle(i32) cannot be used again
    |}]

let%expect_test "must-consume cancel source" =
  show "leaked cancel source"
    {|const backdrop = @import("backdrop")
fn bad(): void {
    const pair = backdrop.with_cancel()
    const src = pair.1
}
|};
  show "deferred close ok"
    {|const backdrop = @import("backdrop")
fn good(): void {
    const pair = backdrop.with_cancel()
    const bd = pair.0
    const src = pair.1
    defer src.close()
    const child = bd.child()
}
|};
  [%expect
    {|
    leaked cancel source:
    E0501: `elem` is never finished on the exit path. Finish this backdrop.CancelSource exactly once, for example with `join()`, `detach()`, or `close()`
    deferred close ok:
    ok
    |}]

let%expect_test "unreachable code" =
  let target =
    {
      Test_harness.default_target with
      Va_base.Target.optimize = Va_base.Target.Release_safe;
    }
  in
  print_endline "unreachable after return:";
  Test_harness.print_mir_errors ~target
    {|fn cleanup(): void {}
fn bad(): i32 {
    return 1
    cleanup()
    return 2
}
|};
  [%expect {|
    unreachable after return:
    E0503: unreachable code
    |}]

let%expect_test "must-consume named containers and globals" =
  show "struct handle leak"
    {|const thread = @import("thread")
struct Box { h: thread.JoinHandle(i32) }
fn bad(): void {
    var box = Box { h: thread.spawn(fn(x: i32): i32 { return x }, [42]) }
}
|};
  show "param struct handle leak"
    {|const thread = @import("thread")
struct Box { h: thread.JoinHandle(i32) }
fn bad(box: Box): void {}
|};
  show "global handle store"
    {|const thread = @import("thread")
var g: ?thread.JoinHandle(i32) = null
fn bad(): void {
    unsafe { g = thread.spawn(fn(x: i32): i32 { return x }, [42]) }
}
|};
  show "struct handle detached ok"
    {|const thread = @import("thread")
struct Box { h: thread.JoinHandle(i32) }
fn good(): void {
    var box = Box { h: thread.spawn(fn(x: i32): i32 { return x }, [42]) }
    box.h.detach()
}
|};
  [%expect
    {|
    struct handle leak:
    E0501: `record` is never finished on the exit path. Finish this Box exactly once, for example with `join()`, `detach()`, or `close()`
    param struct handle leak:
    E0501: `box` is never finished on the exit path. Finish this Box exactly once, for example with `join()`, `detach()`, or `close()`
    global handle store:
    E0501: a handle stored in a mutable global can be forgotten and never finished. Keep it in a local binding and finish it with `join()` or `close()`
    struct handle detached ok:
    ok
    |}]
