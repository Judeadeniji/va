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
    const handle = thread.spawn(fn(x: backdrop.Backdrop): i32 { return 0 }, [bd])
    handle.detach()
}
|};
  show "root backdrop to spawn"
    {|const backdrop = @import("backdrop")
const thread = @import("thread")
fn good(): void {
    const bd = backdrop.root()
    const handle = thread.spawn(fn(x: backdrop.Backdrop): i32 { return 0 }, [bd])
    handle.detach()
}
|};
  [%expect
    {|
    stack backdrop to spawn:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be passed to an unscoped `thread.spawn`. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    root backdrop to spawn:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be passed to an unscoped `thread.spawn`. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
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

let%expect_test "backdrop sink rules" =
  show "return view"
    {|const backdrop = @import("backdrop")
fn bad(bd: backdrop.Backdrop): backdrop.Backdrop { return bd }
|};
  show "struct field"
    {|const backdrop = @import("backdrop")
struct Holder { bd: backdrop.Backdrop }
fn bad(bd: backdrop.Backdrop): bool {
    const h = Holder { bd: bd }
    return h.bd.is_done()
}
|};
  show "nested struct depth2 return"
    {|const backdrop = @import("backdrop")
struct Holder { bd: backdrop.Backdrop }
struct Outer { inner: Holder }
fn bad(o: Outer): Outer { return o }
|};
  show "array"
    {|const backdrop = @import("backdrop")
fn bad(bd: backdrop.Backdrop): bool {
    const xs = [bd, bd]
    return xs[0].is_done()
}
|};
  show "tuple"
    {|const backdrop = @import("backdrop")
fn bad(bd: backdrop.Backdrop): bool {
    const pair = [bd, 1]
    return pair.0.is_done()
}
|};
  show "optional"
    {|const backdrop = @import("backdrop")
fn bad(bd: backdrop.Backdrop): bool {
    const o: ?backdrop.Backdrop = bd
    return bd.is_done()
}
|};
  show "union variant"
    {|const backdrop = @import("backdrop")
enum Choice { View(bd: backdrop.Backdrop), Num(n: i32) }
fn bad(bd: backdrop.Backdrop): bool {
    const c = Choice.View(bd: bd)
    return bd.is_done()
}
|};
  show "union type"
    {|const backdrop = @import("backdrop")
fn bad(bd: backdrop.Backdrop): bool {
    const u: backdrop.Backdrop | i32 = bd
    return bd.is_done()
}
|};
  show "alias return"
    {|const backdrop = @import("backdrop")
type View = backdrop.Backdrop
fn bad(bd: View): View { return bd }
|};
  show "type function result"
    {|const backdrop = @import("backdrop")
fn Wrap(T: type): type { return struct { pub v: T } }
fn bad(bd: backdrop.Backdrop): Wrap(backdrop.Backdrop) { return { v: bd } }
|};
  show "global"
    {|const backdrop = @import("backdrop")
const g = backdrop.root()
|};
  show "heap store"
    {|const backdrop = @import("backdrop")
fn bad(p: *backdrop.Backdrop, bd: backdrop.Backdrop): void {
    unsafe { *p = bd }
    return
}
|};
  show "field assign"
    {|const backdrop = @import("backdrop")
struct Holder { bd: backdrop.Backdrop }
fn bad(bd: backdrop.Backdrop): bool {
    var h: Holder
    h.bd = bd
    return h.bd.is_done()
}
|};
  show "closure capture outside scope"
    {|const backdrop = @import("backdrop")
fn bad(bd: backdrop.Backdrop): bool {
    const f = fn(): bool { return bd.is_done() }
    return f()
}
|};
  show "spawn capture"
    {|const backdrop = @import("backdrop")
const thread = @import("thread")
fn bad(bd: backdrop.Backdrop): void {
    const handle = thread.spawn(fn(): bool { return bd.is_done() })
    handle.detach()
    return
}
|};
  show "extern argument"
    {|const backdrop = @import("backdrop")
extern "c" fn ext(bd: backdrop.Backdrop): void
fn bad(bd: backdrop.Backdrop): void {
    unsafe { ext(bd) }
    return
}
|};
  show "local downward derived ok"
    {|const backdrop = @import("backdrop")
fn read(bd: backdrop.Backdrop): bool { return bd.is_done() }
fn good(bd: backdrop.Backdrop): bool {
    const copy = bd
    const child = copy.child()
    return read(child)
}
|};
  show "scope capture and argument ok"
    {|const backdrop = @import("backdrop")
const thread = @import("thread")
fn good(bd: backdrop.Backdrop): void {
    thread.scope {
        const a = thread.spawn(fn(): bool { return bd.is_done() })
        const b = thread.spawn(fn(x: backdrop.Backdrop): bool { return x.is_done() }, [bd])
        _ = a.join()
        _ = b.join()
    }
    return
}
|};
  show "destructure and owned ok"
    {|const backdrop = @import("backdrop")
struct OwnedHolder { owned: backdrop.OwnedBackdrop }
fn keep(o: backdrop.OwnedBackdrop): OwnedHolder { return OwnedHolder { owned: o } }
fn good(pair: [backdrop.OwnedBackdrop, backdrop.CancelSource]): bool {
    const owned = pair.0
    const src = pair.1
    const bd = owned.backdrop()
    const done = bd.is_done()
    src.close()
    owned.close()
    return done
}
|};
  [%expect
    {|
    return view:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be returned from a function. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    struct field:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be stored in a struct field, tuple, array, or union. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    nested struct depth2 return:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be returned from a function. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    array:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be stored in a struct field, tuple, array, or union. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    tuple:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be stored in a struct field, tuple, array, or union. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    optional:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be wrapped in an optional. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    union variant:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be stored in a struct field, tuple, array, or union. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    union type:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be wrapped in a union or optional. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    alias return:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be returned from a function. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    type function result:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be stored in a struct field, tuple, array, or union. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    global:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be stored in a module global. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    heap store:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be stored through a pointer, into heap storage, or into a module global. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    field assign:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be stored through a pointer, into heap storage, or into a module global. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    closure capture outside scope:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be captured by a closure outside `thread.scope`. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    spawn capture:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be captured by a closure handed to an unscoped `thread.spawn`. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    extern argument:
    E0511: a `backdrop.Backdrop` view is frame-bound and cannot be passed to an extern function. Keep the view in this frame and pass it down to callees, or store and send a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` where it is used
    local downward derived ok:
    ok
    scope capture and argument ok:
    ok
    destructure and owned ok:
    ok
    |}]

(* Escape inventory: one proof program per route a frame reference
   could take out of its frame. Rejection is E0510, except thread
   crossing (E0514) and channel element (E0515) routes, which are
   rejected by the capture and channel classifications. *)
let%expect_test "escape inventory routes" =
  show "generic identity"
    {|fn id(T: type, v: T): T { return v }
fn bad(): []i32 { var buf: [4]i32 = [1, 2, 3, 4]
    return id([]i32, buf[0..2]) }
|};
  show "type function wrap"
    {|fn Wrap(T: type): type { return struct { pub v: T } }
fn bad(): Wrap(Wrap([]i32)) { var buf: [4]i32 = [1, 2, 3, 4]
    return { v: { v: buf[0..2] } } }
|};
  show "generic method"
    {|fn Box(T: type): type { return struct { pub v: T } }
fn Box(T: type).get(self: Box(T)): T { return self.v }
fn bad(): []i32 { var buf: [4]i32 = [1, 2, 3, 4]
    const b: Box([]i32) = { v: buf[0..2] }
    return b.get() }
|};
  show "closure capture return"
    {|fn bad(): fn(): i32 { var buf: [4]i32 = [40, 2, 3, 4]
    return fn(): i32 { return buf[0] } }
|};
  show "closure in struct"
    {|struct Holder { f: fn(): i32 }
fn bad(): Holder { var buf: [4]i32 = [40, 2, 3, 4]
    return Holder { f: fn(): i32 { return buf[0] } } }
|};
  show "nested aggregate"
    {|struct Inner { xs: []i32 }
struct Outer { inner: Inner, pair: [Inner, i32] }
fn bad(): Outer { var buf: [4]i32 = [1, 2, 3, 4]
    return Outer { inner: Inner { xs: buf[0..2] }, pair: [Inner { xs: buf[0..2] }, 1] } }
|};
  show "optional"
    {|fn bad(): ??[]i32 { var buf: [4]i32 = [1, 2, 3, 4]
    return buf[0..2] }
|};
  show "error union"
    {|enum(error) E { Bad }
struct Inner { xs: []i32 }
fn bad(): Inner | E { var buf: [4]i32 = [1, 2, 3, 4]
    return Inner { xs: buf[0..2] } }
|};
  show "switch payload"
    {|enum Shape { Slice(xs: []i32), Empty }
fn bad(): []i32 { var buf: [4]i32 = [1, 2, 3, 4]
    const s = Shape.Slice(xs: buf[0..2])
    switch s {
        case Shape.Slice => |p| { return p }
        case Shape.Empty { return buf[0..0] } } }
|};
  show "defer store outward"
    {|fn bad(out: *[]i32): void { var buf: [4]i32 = [1, 2, 3, 4]
    defer { unsafe { *out = buf[0..2] } }
    return }
|};
  show "errdefer store global"
    {|enum(error) E { Bad }
var saved: []i32 = [0]
fn bad(): void | E { var buf: [4]i32 = [1, 2, 3, 4]
    errdefer { unsafe { saved = buf[0..2] } }
    return E.Bad }
|};
  show "global store"
    {|var saved: []i32 = [0]
fn bad(): void { var buf: [4]i32 = [1, 2, 3, 4]
    unsafe { saved = buf[0..2] } }
|};
  show "global through helper"
    {|var saved: []i32 = [0]
fn stash(xs: []i32): void { unsafe { saved = xs } }
fn bad(): void { var buf: [4]i32 = [1, 2, 3, 4]
    stash(buf[0..2]) }
|};
  show "spawn capture"
    {|const thread = @import("thread")
fn bad(): void { var buf: [4]i32 = [1, 2, 3, 4]
    const h = thread.spawn(fn(): i32 { return buf[0] })
    h.detach() }
|};
  show "scope join return"
    {|const thread = @import("thread")
fn bad(): []const i32 { const buf: [4]i32 = [40, 2, 3, 4]
    var out: []const i32 = buf[0..0]
    thread.scope {
        const h = thread.spawn(fn(): []const i32 { return buf[0..2] })
        const r = h.join()
        if !@is_error(r) { out = r }
    }
    return out }
|};
  show "out parameter into local"
    {|fn stash(out: *[]i32, xs: []i32): void { unsafe { *out = xs } }
fn bad(empty: []i32): []i32 { var buf: [4]i32 = [40, 2, 3, 4]
    var s: []i32 = empty
    stash(&s, buf[0..2])
    return s }
|};
  show "helper out via identity"
    {|fn id(xs: []i32): []i32 { return xs }
fn stash(out: *[]i32, xs: []i32): void { const tmp = id(xs)
    unsafe { *out = tmp } }
fn bad(out: *[]i32): void { var buf: [4]i32 = [40, 2, 3, 4]
    stash(out, buf[0..2]) }
|};
  show "user dupe name collision"
    {|fn dupe(xs: []i32): []i32 { return xs }
fn bad(): []i32 { var buf: [4]i32 = [40, 2, 3, 4]
    return dupe(buf[0..2]) }
|};
  show "generic dupe name collision"
    {|fn dupe(T: type, v: T): T { return v }
fn bad(): []i32 { var buf: [4]i32 = [40, 2, 3, 4]
    return dupe([]i32, buf[0..2]) }
|};
  show "comptime materialized"
    {|fn make(): []i32 { var buf: [4]i32 = [40, 2, 3, 4]
    return buf[0..2] }
const saved = make()
|};
  show "cast keeps provenance"
    {|fn bad(): []i32 { var buf: [4]i32 = [40, 2, 3, 4]
    const xs = buf[0..2]
    return unsafe { @bit_cast(xs) } }
|};
  [%expect
    {|
    generic identity:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    type function wrap:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    generic method:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    closure capture return:
    E0510: `closure` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    closure in struct:
    E0510: `closure` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    nested aggregate:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    optional:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    error union:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    switch payload:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    defer store outward:
    E0510: `buf` points into the current function call and cannot escape via store through pointer, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    errdefer store global:
    E0510: `buf` points into the current function call and cannot escape via store through pointer, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    global store:
    E0510: `buf` points into the current function call and cannot escape via store through pointer, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    global through helper:
    E0510: `buf` points into the current function call and cannot escape via value stored in a module global by the callee, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    spawn capture:
    E0514: captured variable `buf` cannot cross to another thread in safe code, because it is a `var`, so this thread may write it while the child reads it. Bind a `const` copy for the child, or share through a synchronized type. Copy the data into the child, share it through a synchronized type, or wrap the spawn in `unsafe { ... }` if you have arranged the synchronization yourself
    scope join return:
    E0514: the child's return value cannot cross to another thread in safe code, because it contains a slice, and a mutable alias of the same storage may be written concurrently (a `[]const` view does not stop that). Copy the data into the child, share it through a synchronized type, or wrap the spawn in `unsafe { ... }` if you have arranged the synchronization yourself
    out parameter into local:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    helper out via identity:
    E0510: `buf` points into the current function call and cannot escape via store through an out-parameter, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    user dupe name collision:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    generic dupe name collision:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    comptime materialized:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    cast keeps provenance:
    E0510: `buf` points into the current function call and cannot escape via return value, because it would dangle after the function returns. Return a copy, or allocate it somewhere that lives longer
    |}]
