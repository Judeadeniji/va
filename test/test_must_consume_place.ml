(* Nested-field place borrowing: a borrow method on a field place
   creates no must-consume obligation, a move out of a field place
   updates the parent, and sibling places stay available. This is
   the shape an annotated container wrapping another container
   needs: [String] over [List(u8)], here [Holder] over [Box]. *)

let show label source =
  print_endline (label ^ ":");
  Test_harness.print_mir_errors source

let prelude =
  {|
#[must_consume(using = [close, deinit])]
pub struct Box {
    v: i32
}
pub fn Box.get(self: Box): i32 {
    return self.v
}
pub fn Box.close(self: Box): void {
    return
}
pub fn Box.deinit(self: *Box): void {
    _ = self.v
}
pub fn make(): Box {
    return Box { v: 7 }
}
#[must_consume(using = [deinit])]
pub struct Holder {
    b: Box,
    n: i32
}
pub fn Holder.peek(self: Holder): i32 {
    return self.b.get()
}
pub fn Holder.peek_ptr(self: *Holder): i32 {
    return self.b.get()
}
pub fn Holder.deinit(self: *Holder): void {
    self.b.close()
}
pub struct Pair {
    a: Box,
    b: Box
}
pub struct OuterPair {
    p: Pair
}
pub struct OptHolder {
    b: ?Box
}
|}

let case label body = show label (prelude ^ body)

let%expect_test "must_consume field place borrow" =
  case "annotated holder peek"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    const n = h.peek() + h.peek_ptr()
    h.deinit()
    return n
}
|};
  case "field borrow then finish"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    const n = h.b.get() + h.b.get()
    h.b.close()
    return n + h.n
}
|};
  case "field borrow forgotten"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    const n = h.b.get()
    return n
}
|};
  case "pair borrow both then finish both"
    {|pub fn main(): i32 {
    var p = Pair { a: make(), b: make() }
    const n = p.a.get() + p.b.get()
    p.a.close()
    p.b.close()
    return n
}
|};
  case "pair borrow one finish one"
    {|pub fn main(): i32 {
    var p = Pair { a: make(), b: make() }
    const n = p.a.get()
    p.a.close()
    return n
}
|};
  [%expect
    {|
    annotated holder peek:
    ok
    field borrow then finish:
    ok
    field borrow forgotten:
    E0501: `h` is never finished on the exit path. Finish this Holder exactly once using one of: `deinit(self: *Holder): void`, or transfer it to the caller by returning it
    pair borrow both then finish both:
    ok
    pair borrow one finish one:
    E0501: `p` is never finished on the exit path. Finish this Pair exactly once using one of: `close(self: Box): void`; `deinit(self: *Box): void`, or transfer it to the caller by returning it
    |}]

let%expect_test "must_consume field move out and partial move" =
  case "field move out"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    var x = h.b
    x.close()
    return h.n
}
|};
  case "borrow then move out"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    const n = h.b.get()
    var x = h.b
    x.close()
    return n
}
|};
  case "move out then finish parent"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    var x = h.b
    x.close()
    h.deinit()
    return 0
}
|};
  case "move out then borrow parent"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    var x = h.b
    x.close()
    const n = h.peek()
    return n
}
|};
  case "partial move sibling finishes"
    {|pub fn main(): i32 {
    var p = Pair { a: make(), b: make() }
    var x = p.a
    x.close()
    p.b.close()
    return 0
}
|};
  case "field replacement after move out"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    var x = h.b
    x.close()
    h.b = make()
    const n = h.b.get()
    h.b.close()
    return n
}
|};
  case "field replacement after move forgotten"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    var x = h.b
    x.close()
    h.b = make()
    const n = h.b.get()
    return n
}
|};
  case "field replacement live"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    h.b = make()
    h.b.close()
    return 0
}
|};
  [%expect
    {|
    field move out:
    ok
    borrow then move out:
    ok
    move out then finish parent:
    E0502: this value contains a handle that was already taken out of it, so the whole value cannot be finished now: that would finish the taken handle twice. Finish the remaining handles where they are
    move out then borrow parent:
    E0502: this value contains a handle that was already taken out of it, so the whole value cannot be borrowed now: that would duplicate the taken handle. Finish the remaining handles where they are
    partial move sibling finishes:
    ok
    field replacement after move out:
    ok
    field replacement after move forgotten:
    E0501: `b` is never finished on the exit path. Finish this Box exactly once using one of: `close(self: Box): void`; `deinit(self: *Box): void`, or transfer it to the caller by returning it
    field replacement live:
    E0501: field `b` is overwritten before the Box it holds is finished with. Finish the old value first, or transfer it out before replacing it
    |}]

let%expect_test "must_consume nested and optional places" =
  case "nested borrow then finish both"
    {|pub fn main(): i32 {
    var o = OuterPair { p: Pair { a: make(), b: make() } }
    const n = o.p.a.get()
    o.p.a.close()
    o.p.b.close()
    return n
}
|};
  case "nested borrow then move sibling"
    {|pub fn main(): i32 {
    var o = OuterPair { p: Pair { a: make(), b: make() } }
    const n = o.p.a.get()
    var x = o.p.a
    x.close()
    o.p.b.close()
    return n
}
|};
  case "nested plain read forgotten"
    {|pub fn main(): i32 {
    var o = OuterPair { p: Pair { a: make(), b: make() } }
    const n = o.p.a.v
    return n
}
|};
  case "return nested whole"
    {|pub fn take(o: OuterPair): Pair {
    return o.p
}
pub fn main(): i32 {
    var o = OuterPair { p: Pair { a: make(), b: make() } }
    var x = take(o)
    x.a.close()
    x.b.close()
    return 0
}
|};
  case "optional field unwrap borrow"
    {|pub fn main(): i32 {
    var h = OptHolder { b: make() }
    const n = h.b.?.get()
    h.b.?.close()
    return n
}
|};
  case "optional field unwrap move out"
    {|pub fn main(): i32 {
    var h = OptHolder { b: make() }
    var x = h.b.?
    x.close()
    return 0
}
|};
  case "pointer finisher one field of pair"
    {|pub fn main(): i32 {
    var p = Pair { a: make(), b: make() }
    p.a.deinit()
    return 0
}
|};
  case "pointer finisher both fields"
    {|pub fn main(): i32 {
    var p = Pair { a: make(), b: make() }
    p.a.deinit()
    p.b.deinit()
    return 0
}
|};
  [%expect
    {|
    nested borrow then finish both:
    ok
    nested borrow then move sibling:
    ok
    nested plain read forgotten:
    E0501: `o` is never finished on the exit path. Finish this OuterPair exactly once using one of: `close(self: Box): void`; `deinit(self: *Box): void`, or transfer it to the caller by returning it
    return nested whole:
    ok
    optional field unwrap borrow:
    ok
    optional field unwrap move out:
    ok
    pointer finisher one field of pair:
    E0501: `p` is never finished on the exit path. Finish this Pair exactly once using one of: `close(self: Box): void`; `deinit(self: *Box): void`, or transfer it to the caller by returning it
    pointer finisher both fields:
    ok
    |}]

let%expect_test "must_consume defer obligation identity" =
  case "defer then borrow"
    {|pub fn main(): i32 {
    var b = make()
    defer b.close()
    return b.get()
}
|};
  case "defer pointer then borrow"
    {|pub fn main(): i32 {
    var b = make()
    defer b.deinit()
    return b.get()
}
|};
  case "defer then return"
    {|pub fn f(): Box {
    var b = make()
    defer b.close()
    return b
}
pub fn main(): i32 {
    var b = f()
    b.close()
    return 0
}
|};
  case "defer pointer then return"
    {|pub fn f(): Box {
    var b = make()
    defer b.deinit()
    return b
}
pub fn main(): i32 {
    var b = f()
    b.close()
    return 0
}
|};
  case "defer then move"
    {|pub fn consume(b: Box): void {
    b.close()
}
pub fn main(): i32 {
    var b = make()
    defer b.close()
    consume(b)
    return 0
}
|};
  case "defer field then borrow"
    {|pub fn main(): i32 {
    var h = Holder { b: make(), n: 1 }
    defer h.b.close()
    return h.b.get() + h.n
}
|};
  case "defer reassign then finish new"
    {|pub fn main(): i32 {
    var b = make()
    defer b.close()
    b = make()
    b.close()
    return 0
}
|};
  case "conditional defer"
    {|pub fn main(): i32 {
    var b = make()
    if b.v == 7 {
        defer b.close()
    }
    return 0
}
|};
  case "conditional defer else finish"
    {|pub fn main(): i32 {
    var b = make()
    if b.v == 7 {
        defer b.close()
    } else {
        b.close()
    }
    return 0
}
|};
  [%expect {|
    defer then borrow:
    ok
    defer pointer then borrow:
    ok
    defer then return:
    E0502: `b` is already scheduled to be finished by a `defer`, so it cannot also be returned here
    defer pointer then return:
    E0502: `b` is already scheduled to be finished by a `defer`, so it cannot also be returned here
    defer then move:
    E0502: `b` is already scheduled to be finished by a `defer`, so it cannot also be finished or moved here
    E0502: `b` was already finished with, so this Box cannot be used again
    defer field then borrow:
    ok
    defer reassign then finish new:
    ok
    conditional defer:
    E0501: `b` is never finished on the exit path. Finish this Box exactly once using one of: `close(self: Box): void`; `deinit(self: *Box): void`, or transfer it to the caller by returning it
    conditional defer else finish:
    ok
    |}]

let%expect_test "must_consume errdefer obligation identity" =
  case "errdefer then return success"
    {|enum(error) E { Bad }
pub fn f(fail: bool): Box | E {
    var b = make()
    errdefer b.close()
    if fail {
        return E.Bad
    }
    return b
}
pub fn main(): i32 {
    const r = f(false)
    if @is_error(r) {
        return 1
    }
    var b = r
    b.close()
    return 0
}
|};
  case "errdefer pointer then return success"
    {|enum(error) E { Bad }
pub fn f(fail: bool): Box | E {
    var b = make()
    errdefer b.deinit()
    const n = b.get()
    _ = n
    if fail {
        return E.Bad
    }
    return b
}
pub fn main(): i32 {
    const r = f(false)
    if @is_error(r) {
        return 1
    }
    var b = r
    b.close()
    return 0
}
|};
  case "errdefer success forgotten"
    {|enum(error) E { Bad }
pub fn f(fail: bool): i32 | E {
    var b = make()
    errdefer b.close()
    if fail {
        return E.Bad
    }
    return 0
}
pub fn main(): i32 {
    const r = f(false)
    if @is_error(r) {
        return 1
    }
    return r
}
|};
  case "errdefer then move"
    {|enum(error) E { Bad }
pub fn consume(b: Box): void {
    b.close()
}
pub fn f(fail: bool): i32 | E {
    var b = make()
    errdefer b.close()
    consume(b)
    if fail {
        return E.Bad
    }
    return 0
}
pub fn main(): i32 {
    const r = f(false)
    if @is_error(r) {
        return 1
    }
    return r
}
|};
  [%expect {|
    errdefer then return success:
    ok
    errdefer pointer then return success:
    ok
    errdefer success forgotten:
    E0501: `b` is never finished on the exit path. Finish this Box exactly once using one of: `close(self: Box): void`; `deinit(self: *Box): void`, or transfer it to the caller by returning it
    errdefer then move:
    E0502: `b` is already scheduled to be finished by a `defer`, so it cannot also be finished or moved here
    |}]
