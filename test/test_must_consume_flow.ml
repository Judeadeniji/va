(* #[must_consume(using = [...])] gate 2: flow enforcement for user
   types. Covers the design section 5 flow cases and the GPT review
   flow cases: forgotten, double finish, borrow vs finisher, transfer
   without laundering, hand-back, nested fields, generics, discard,
   zeroed, storage, closure and spawn transfer. Deferred: channel
   payloads and container element ownership (container ownership
   work), allocator owners (pinning gate), table deletion (gate 3). *)

let show label source =
  print_endline (label ^ ":");
  Test_harness.print_mir_errors source

let prelude =
  {|
#[must_consume(using = [close, detach])]
pub struct Conn {
    fd: i32
}
pub fn Conn.read(self: Conn): i32 {
    return self.fd
}
pub fn Conn.close(self: Conn): void {
    return
}
pub fn Conn.detach(self: Conn): i32 {
    return self.fd
}
pub fn make(): Conn {
    return Conn { fd: 3 }
}
|}

let case label body = show label (prelude ^ body)

let%expect_test "must_consume forgotten and double finish" =
  case "forgotten" {|pub fn main(): i32 {
    var c = make()
    return 0
}
|};
  case "borrow then finish"
    {|pub fn main(): i32 {
    var c = make()
    const n = c.read()
    c.close()
    return n
}
|};
  case "double finish"
    {|pub fn main(): i32 {
    var c = make()
    c.close()
    c.close()
    return 0
}
|};
  case "branch only"
    {|pub fn main(): i32 {
    var c = make()
    if c.fd == 3 {
        c.close()
    }
    return 0
}
|};
  case "both branches"
    {|pub fn main(): i32 {
    var c = make()
    if c.fd == 3 {
        c.close()
    } else {
        _ = c.detach()
    }
    return 0
}
|};
  case "defer then close"
    {|pub fn main(): i32 {
    var c = make()
    defer c.close()
    c.close()
    return 0
}
|};
  case "defer only"
    {|pub fn main(): i32 {
    var c = make()
    defer c.close()
    return c.read()
}
|};
  [%expect {|
    forgotten:
    E0501: `c` is never finished on the exit path. Finish this Conn exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    borrow then finish:
    ok
    double finish:
    E0502: `c` was already finished with, so this Conn cannot be used again
    branch only:
    E0501: `c` is never finished on the exit path. Finish this Conn exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    both branches:
    ok
    defer then close:
    E0502: `c` is already scheduled to be finished by a `defer`, so it cannot also be finished or moved here
    E0502: `c` was already finished with, so this Conn cannot be used again
    defer only:
    ok
    |}]

let%expect_test "must_consume transfer and discard" =
  case "laundering drop"
    {|pub fn drop_it(c: Conn): void {
    return
}
pub fn main(): i32 {
    drop_it(make())
    return 0
}
|};
  case "transfer finishes"
    {|pub fn drop_it(c: Conn): void {
    c.close()
}
pub fn main(): i32 {
    drop_it(make())
    return 0
}
|};
  case "discard" {|pub fn main(): i32 {
    _ = make()
    return 0
}
|};
  case "statement discard" {|pub fn main(): i32 {
    make()
    return 0
}
|};
  case "copy then finish copy"
    {|pub fn main(): i32 {
    var c = make()
    var d = c
    d.close()
    c.close()
    return 0
}
|};
  case "overwrite live"
    {|pub fn main(): i32 {
    var c = make()
    c = make()
    c.close()
    return 0
}
|};
  [%expect {|
    laundering drop:
    E0501: `c` is never finished on the exit path. Finish this Conn exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    transfer finishes:
    ok
    discard:
    E0501: this value must be finished exactly once, so it cannot be                discarded with `_ = ...`. Finish it with one of its declared                finishers, or transfer it to another owner
    statement discard:
    E0501: `call` is never finished on the exit path. Finish this Conn exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    copy then finish copy:
    E0502: `c` was already finished with, so this Conn cannot be used again
    overwrite live:
    E0501: `c` is overwritten before being finished with. Finish this Conn first, using one of: `close(self: Conn): void`; `detach(self: Conn): i32`
    |}]

let%expect_test "must_consume propagation through aggregates" =
  case "optional forgotten"
    {|pub fn main(): i32 {
    var c: ?Conn = make()
    return 0
}
|};
  case "optional extracted"
    {|pub fn main(): i32 {
    var c: ?Conn = make()
    if (c) |x| {
        x.close()
    }
    return 0
}
|};
  case "optional assigned null"
    {|pub fn main(): i32 {
    var c: ?Conn = make()
    c = null
    return 0
}
|};
  case "tuple forgotten"
    {|pub fn main(): i32 {
    var p = [make(), 1]
    return 0
}
|};
  case "tuple extracted"
    {|pub fn main(): i32 {
    var p: [Conn, Conn] = [make(), make()]
    p.0.close()
    p.1.close()
    return 0
}
|};
  case "struct wrapper forgotten"
    {|pub struct Box {
    c: Conn
}
pub fn main(): i32 {
    var b = Box { c: make() }
    return 0
}
|};
  case "struct wrapper finished"
    {|pub struct Box {
    c: Conn
}
pub fn main(): i32 {
    var b = Box { c: make() }
    b.c.close()
    return 0
}
|};
  case "partial move"
    {|pub struct Pair {
    a: Conn,
    b: Conn
}
pub fn main(): i32 {
    var p = Pair { a: make(), b: make() }
    p.a.close()
    return 0
}
|};
  case "field replacement"
    {|pub struct Box {
    c: Conn
}
pub fn main(): i32 {
    var b = Box { c: make() }
    b.c = make()
    b.c.close()
    return 0
}
|};
  case "union forgotten"
    {|pub fn main(): i32 {
    var u: Conn | i32 = make()
    return 0
}
|};
  case "enum payload forgotten"
    {|pub enum Holder {
    One(c: Conn),
    Empty
}
pub fn main(): i32 {
    var h = Holder.One(c: make())
    return 0
}
|};
  [%expect {|
    optional forgotten:
    E0501: `c` is never finished on the exit path. Finish this ?Conn exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    optional extracted:
    ok
    optional assigned null:
    E0501: `c` is never finished on the exit path. Finish this ?Conn exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    E0501: `c` is overwritten before being finished with. Finish this ?Conn first, using one of: `close(self: Conn): void`; `detach(self: Conn): i32`
    tuple forgotten:
    E0501: `p` is never finished on the exit path. Finish this [Conn, i32] exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    tuple extracted:
    ok
    struct wrapper forgotten:
    E0501: `b` is never finished on the exit path. Finish this Box exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    struct wrapper finished:
    ok
    partial move:
    E0501: `p` is never finished on the exit path. Finish this Pair exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    field replacement:
    E0501: field `c` is overwritten before the Conn it holds                              is finished with. Finish the old value first, or                              transfer it out before replacing it
    union forgotten:
    E0501: `u` is never finished on the exit path. Finish this (Conn | i32) exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    enum payload forgotten:
    E0501: `h` is never finished on the exit path. Finish this Holder exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    |}]

let%expect_test "must_consume nested fields and hand-back" =
  show "nested finisher forgets field"
    {|#[must_consume(using = [close])]
pub struct Inner {
    fd: i32
}
pub fn Inner.close(self: Inner): void {
    return
}
#[must_consume(using = [close])]
pub struct Pool {
    inner: Inner
}
pub fn Pool.close(self: Pool): void {
    return
}
pub fn main(): i32 {
    var p = Pool { inner: Inner { fd: 1 } }
    p.close()
    return 0
}
|};
  show "nested finisher finishes field"
    {|#[must_consume(using = [close])]
pub struct Inner {
    fd: i32
}
pub fn Inner.close(self: Inner): void {
    return
}
#[must_consume(using = [close])]
pub struct Pool {
    inner: Inner
}
pub fn Pool.close(self: Pool): void {
    self.inner.close()
}
pub fn main(): i32 {
    var p = Pool { inner: Inner { fd: 1 } }
    p.close()
    return 0
}
|};
  show "hand-back same type"
    {|#[must_consume(using = [reset, close])]
pub struct R {
    fd: i32
}
pub fn R.reset(self: R): R {
    return self
}
pub fn R.close(self: R): void {
    return
}
pub fn main(): i32 {
    var r = R { fd: 1 }
    var s = r.reset()
    s.close()
    return 0
}
|};
  show "hand-back tuple forgotten half"
    {|#[must_consume(using = [split, close])]
pub struct S {
    fd: i32
}
pub fn S.split(self: S): [S, S] {
    return [self, S { fd: 2 }]
}
pub fn S.close(self: S): void {
    return
}
pub fn main(): i32 {
    var s = S { fd: 1 }
    var pair = s.split()
    pair.0.close()
    return 0
}
|};
  [%expect {|
    nested finisher forgets field:
    E0501: `self` is never finished on the exit path. Finish this Pool exactly once using one of: `close(self: Pool): void`, or transfer it to the caller by returning it
    nested finisher finishes field:
    ok
    hand-back same type:
    ok
    hand-back tuple forgotten half:
    E0501: `pair` is never finished on the exit path. Finish this [S, S] exactly once using one of: `split(self: S): [S, S]`; `close(self: S): void`, or transfer it to the caller by returning it
    |}]

let%expect_test "must_consume generics and alias" =
  case "generic box forgotten"
    {|pub fn Box(T: type): type {
    return struct { pub value: T }
}
pub fn main(): i32 {
    var b: Box(Conn) = { value: make() }
    return 0
}
|};
  case "generic box plain"
    {|pub fn Box(T: type): type {
    return struct { pub value: T }
}
pub fn main(): i32 {
    var b: Box(i32) = { value: 3 }
    return b.value
}
|};
  case "generic discard"
    {|pub fn discard(T: type, value: T): void {
    return
}
pub fn main(): i32 {
    discard(Conn, make())
    return 0
}
|};
  show "annotated generic forgotten"
    {|#[must_consume(using = [deinit])]
pub fn Arena(T: type): type {
    return struct { pub value: T }
}
pub fn Arena(T: type).deinit(self: Arena(T)): void {
    _ = self.value
}
pub fn main(): i32 {
    var a: Arena(i32) = { value: 3 }
    return 0
}
|};
  show "annotated generic finished"
    {|#[must_consume(using = [deinit])]
pub fn Arena(T: type): type {
    return struct { pub value: T }
}
pub fn Arena(T: type).deinit(self: Arena(T)): void {
    _ = self.value
}
pub fn main(): i32 {
    var a: Arena(i32) = { value: 3 }
    a.deinit()
    return 0
}
|};
  case "alias forgotten"
    {|pub type Alias = Conn
pub fn main(): i32 {
    var c: Alias = make()
    return 0
}
|};
  [%expect {|
    generic box forgotten:
    E0501: `b` is never finished on the exit path. Finish this Box(Conn) exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    generic box plain:
    ok
    generic discard:
    E0501: `value` is never finished on the exit path. Finish this Conn exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    annotated generic forgotten:
    E0501: `a` is never finished on the exit path. Finish this Arena(i32) exactly once using one of: `deinit(self: Arena(T)): void`, or transfer it to the caller by returning it
    annotated generic finished:
    ok
    alias forgotten:
    E0501: `c` is never finished on the exit path. Finish this Conn exactly once using one of: `close(self: Conn): void`; `detach(self: Conn): i32`, or transfer it to the caller by returning it
    |}]

let%expect_test "must_consume zeroed storage closure spawn" =
  case "global"
    {|pub var stash: ?Conn = null
pub fn main(): i32 {
    unsafe { stash = make() }
    return 0
}
|};
  case "closure capture called"
    {|pub fn main(): i32 {
    var c = make()
    const f = fn(): void { c.close() }
    f()
    return 0
}
|};
  case "closure passed"
    {|pub fn run(f: fn(): void): void {
    f()
}
pub fn main(): i32 {
    var c = make()
    run(fn(): void { c.close() })
    return 0
}
|};
  case "spawn argument"
    {|const thread = @import("thread")
pub fn worker(c: Conn): void {
    c.close()
}
pub fn main(): void | error {
    const handle = thread.spawn(worker, [make()])
    handle.join()?
    return
}
|};
  case "pointer finisher double"
    {|#[must_consume(using = [deinit])]
pub struct Owner {
    fd: i32
}
pub fn Owner.deinit(self: *Owner): void {
    _ = self.fd
}
pub fn main(): i32 {
    var o = Owner { fd: 1 }
    o.deinit()
    o.deinit()
    return 0
}
|};
  [%expect {|
    global:
    E0501: a handle stored in a mutable global can be forgotten and never finished. Keep it in a local binding and finish it using one of: `close(self: Conn): void`; `detach(self: Conn): i32`
    closure capture called:
    ok
    closure passed:
    E0501: this closure captured a handle that must be                         finished exactly once, so it cannot be passed to                         another function. Call it directly here, or pass                         the handle itself instead
    spawn argument:
    ok
    pointer finisher double:
    E0502: `o` was already moved or finished, so this Owner cannot be used again
    |}]

let%expect_test "must_consume deferred pointer finisher" =
  show "defer pointer only"
    {|#[must_consume(using = [deinit])]
pub struct Owner { fd: i32 }
pub fn Owner.deinit(self: *Owner): void { _ = self.fd }
pub fn main(): i32 {
    var o = Owner { fd: 1 }
    defer o.deinit()
    return o.fd
}
|};
  show "defer pointer then finish"
    {|#[must_consume(using = [deinit])]
pub struct Owner { fd: i32 }
pub fn Owner.deinit(self: *Owner): void { _ = self.fd }
pub fn main(): i32 {
    var o = Owner { fd: 1 }
    defer o.deinit()
    o.deinit()
    return 0
}
|};
  show "defer pointer then reassign"
    {|#[must_consume(using = [deinit])]
pub struct Owner { fd: i32 }
pub fn Owner.deinit(self: *Owner): void { _ = self.fd }
pub fn main(): i32 {
    var o = Owner { fd: 1 }
    defer o.deinit()
    o = Owner { fd: 2 }
    return 0
}
|};
  show "errdefer pointer transfer"
    {|#[must_consume(using = [deinit])]
pub struct Owner { fd: i32 }
pub fn Owner.deinit(self: *Owner): void { _ = self.fd }
enum(error) E { Bad }
pub fn make(fail: bool): Owner | E {
    var o = Owner { fd: 1 }
    errdefer o.deinit()
    if fail { return E.Bad }
    return o
}
pub fn main(): i32 {
    const r = make(false)
    if @is_error(r) { return 1 }
    var o = r
    o.deinit()
    return 0
}
|};
  [%expect {|
    defer pointer only:
    ok
    defer pointer then finish:
    E0502: `o` was already moved or finished, so this Owner cannot be used again
    defer pointer then reassign:
    E0501: `o` is overwritten before being finished with. Finish this Owner first, using one of: `deinit(self: *Owner): void`
    errdefer pointer transfer:
    ok
    |}]
