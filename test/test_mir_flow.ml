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
    E0501: `handle` is never finished on the exit path. Finish this thread.JoinHandle(i32) exactly once using one of: `join(self: thread.JoinHandle(T)): T | thread.PanicError`; `detach(self: thread.JoinHandle(T)): void`, or transfer it to the caller by returning it
    conditional consume:
    E0501: `handle` is never finished on the exit path. Finish this thread.JoinHandle(i32) exactly once using one of: `join(self: thread.JoinHandle(T)): T | thread.PanicError`; `detach(self: thread.JoinHandle(T)): void`, or transfer it to the caller by returning it
    joined handle ok:
    ok
    use after detach:
    E0502: `handle` was already finished with, so this thread.JoinHandle(i32) cannot be used again
    |}]

let%expect_test "must-consume cancel source and owned backdrop" =
  show "leaked cancel source"
    {|const backdrop = @import("backdrop")
const mem = @import("mem")
fn bad(alloc: mem.Allocator): void | mem.AllocError {
    const pair = backdrop.with_cancel(alloc)?
    const owned = pair.0
    const src = pair.1
    owned.close()
}
|};
  show "leaked owned backdrop"
    {|const backdrop = @import("backdrop")
const mem = @import("mem")
fn bad(alloc: mem.Allocator): void | mem.AllocError {
    const pair = backdrop.with_cancel(alloc)?
    const owned = pair.0
    const src = pair.1
    src.close()
}
|};
  show "deferred closes and clone ok"
    {|const backdrop = @import("backdrop")
const mem = @import("mem")
fn good(alloc: mem.Allocator): void | mem.AllocError {
    const pair = backdrop.with_cancel(alloc)?
    const owned = pair.0
    const src = pair.1
    defer src.close()
    defer owned.close()
    const clone = owned.clone()
    defer clone.close()
    const child = clone.backdrop().child()
}
|};
  show "use after owned close"
    {|const backdrop = @import("backdrop")
const mem = @import("mem")
fn bad(alloc: mem.Allocator): void | mem.AllocError {
    const pair = backdrop.with_cancel(alloc)?
    const owned = pair.0
    const src = pair.1
    owned.close()
    const clone = owned.clone()
    clone.close()
    src.close()
}
|};
  show "old no-argument with_cancel"
    {|const backdrop = @import("backdrop")
fn bad(): void {
    const pair = backdrop.with_cancel()
}
|};
  [%expect
    {|
    leaked cancel source:
    E0501: `src` is never finished on the exit path. Finish this backdrop.CancelSource exactly once using one of: `close(self: CancelSource): void`, or transfer it to the caller by returning it
    leaked owned backdrop:
    E0501: `owned` is never finished on the exit path. Finish this backdrop.OwnedBackdrop exactly once using one of: `close(self: OwnedBackdrop): void`, or transfer it to the caller by returning it
    deferred closes and clone ok:
    ok
    use after owned close:
    E0502: `owned` was already finished with, so this backdrop.OwnedBackdrop cannot be used again
    old no-argument with_cancel:
    E0302: backdrop.with_cancel takes an allocator: write `backdrop.with_cancel(alloc)`, which returns `[backdrop.OwnedBackdrop, backdrop.CancelSource] | mem.AllocError`. The node storage comes from that allocator and is retained until the allocator is torn down; derive views with `owned.backdrop()` and close the owned handle exactly once
    |}]

let%expect_test "unreachable code" =
  let target =
    {
      Test_harness.default_target with
      Va_base.Target.optimize = Va_base.Target.Release_safe;
    }
  in
  let show name source =
    print_endline (name ^ ":");
    Test_harness.print_mir_errors ~target source
  in
  show "unreachable after return"
    {|fn cleanup(): void {}
fn bad(): i32 {
    return 1
    cleanup()
    return 2
}
|};
  show "unreachable after panic"
    {|fn bad(c: bool): void {
    if c {
        panic("hrlo")
        var x = 1
        assert(x == 1, "y")
    }
}
|};
  show "unreachable after never call"
    {|fn die(): never { panic("x") }
fn bad(): void {
    var x = die()
    var y = 1
    assert(y == 1, "z")
}
|};
  show "unreachable after diverging if"
    {|fn bad(c: bool): void {
    if c { panic("x") } else { panic("y") }
    var x = 1
    assert(x == 1, "y")
}
|};
  show "unreachable after infinite loop"
    {|fn bad(): void {
    while true {
    }
    var x = 1
    assert(x == 1, "y")
}
|};
  show "conditional panic is reachable"
    {|fn good(c: bool): i32 {
    if c { panic("x") }
    var x = 1
    assert(x == 1, "y")
    return x
}
|};
  show "loop with break is reachable"
    {|fn good(c: bool): i32 {
    while true {
        if c { break }
        return 1
    }
    return 2
}
|};
  [%expect
    {|
    unreachable after return:
    E0503: unreachable code: this can never run
    unreachable after panic:
    E0503: unreachable code: this can never run
    unreachable after never call:
    E0503: unreachable code: this can never run
    unreachable after diverging if:
    E0503: unreachable code: this can never run
    unreachable after infinite loop:
    E0503: unreachable code: this can never run
    conditional panic is reachable:
    ok
    loop with break is reachable:
    ok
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
    E0501: `box` is never finished on the exit path. Finish this Box exactly once using one of: `join(self: thread.JoinHandle(T)): T | thread.PanicError`; `detach(self: thread.JoinHandle(T)): void`, or transfer it to the caller by returning it
    param struct handle leak:
    E0501: `box` is never finished on the exit path. Finish this Box exactly once using one of: `join(self: thread.JoinHandle(T)): T | thread.PanicError`; `detach(self: thread.JoinHandle(T)): void`, or transfer it to the caller by returning it
    global handle store:
    E0501: a handle stored in a mutable global can be forgotten and never finished. Keep it in a local binding and finish it using one of: `join(self: thread.JoinHandle(T)): T | thread.PanicError`; `detach(self: thread.JoinHandle(T)): void`
    struct handle detached ok:
    ok
    |}]
