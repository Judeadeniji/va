let show name source =
  print_endline (name ^ ":");
  Test_harness.print_mir_errors source

let%expect_test "must-consume join handle" =
  show "leaked handle"
    {|const thread = @import("thread")
fn bad(): void {
    handle = thread.spawn(fn(x: i32): i32 { x }, [42])
}
|};
  show "conditional consume"
    {|const thread = @import("thread")
fn bad(flag: bool): void {
    handle = thread.spawn(fn(x: i32): i32 { x }, [42])
    if flag { handle.detach() }
}
|};
  show "joined handle ok"
    {|const thread = @import("thread")
fn good(): i32 | thread.PanicError {
    handle = thread.spawn(fn(x: i32): i32 { x }, [42])
    handle.join()?
}
|};
  show "use after detach"
    {|const thread = @import("thread")
fn bad(): void {
    handle = thread.spawn(fn(x: i32): i32 { x }, [42])
    handle.detach()
    handle.detach()
}
|};
  [%expect
    {|
    leaked handle:
    E0501: thread.JoinHandle(i32) `call` not consumed on exit path (created at byte 63; join/detach or close it, D-CTL-9 must-consume)
    conditional consume:
    E0501: thread.JoinHandle(i32) `call` not consumed on exit path (created at byte 73; join/detach or close it, D-CTL-9 must-consume)
    joined handle ok:
    ok
    use after detach:
    E0502: use of consumed thread.JoinHandle(i32) `handle` (D-CTL-9 must-consume)
    |}]

let%expect_test "must-consume cancel source" =
  show "leaked cancel source"
    {|const backdrop = @import("backdrop")
fn bad(): void {
    pair = backdrop.with_cancel()
    src = pair.1
}
|};
  show "deferred close ok"
    {|const backdrop = @import("backdrop")
fn good(): void {
    pair = backdrop.with_cancel()
    bd = pair.0
    src = pair.1
    defer src.close()
    child = bd.child()
}
|};
  [%expect
    {|
    leaked cancel source:
    E0501: backdrop.CancelSource `elem` not consumed on exit path (created at byte 98; join/detach or close it, D-CTL-9 must-consume)
    deferred close ok:
    ok
    |}]

let%expect_test "unreachable code" =
  let target =
    {
      Test_harness.default_target with
      Va_base.Target.mode = Va_base.Target.Release_safe;
    }
  in
  print_endline "unreachable after return:";
  Test_harness.print_mir_errors ~target
    {|fn cleanup(): void {}
fn bad(): i32 {
    return 1
    cleanup()
    2
}
|};
  [%expect
    {|
    unreachable after return:
    E0503: unreachable code (D-CTL-7, flow-proven by D-CTL-9)
    |}]
