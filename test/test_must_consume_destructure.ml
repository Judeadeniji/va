(* Destructuring a placeless aggregate: a tuple or record literal,
   or a call result, taken apart where it stands. Each must-consume
   field carries its obligation out, sibling fields (plain or
   must-consume, in any order) stay available, and the aggregate
   obligation is discharged once every must-consume leaf is out.
   This is the shape [var [xs, n] = [make_list(alloc)?, 2]] needs
   now that the owning containers are must-consume. *)

let show label source =
  print_endline (label ^ ":");
  Test_harness.print_mir_errors source

let prelude =
  {|
#[must_consume(using = [close])]
pub struct Conn {
    fd: i32
}
pub fn Conn.close(self: Conn): void {
    return
}
pub fn make(): Conn {
    return Conn { fd: 3 }
}
pub fn pair(): [Conn, Conn] {
    return [make(), make()]
}
|}

let case label body = show label (prelude ^ body)

let%expect_test "must_consume destructure placeless aggregate" =
  case "tuple literal handle then plain"
    {|pub fn main(): i32 {
    var [c, n] = [make(), i32(2)]
    c.close()
    return n
}
|};
  case "tuple literal plain then handle"
    {|pub fn main(): i32 {
    var [n, c] = [i32(2), make()]
    c.close()
    return n
}
|};
  case "tuple literal two handles"
    {|pub fn main(): i32 {
    var [a, b] = [make(), make()]
    a.close()
    b.close()
    return 0
}
|};
  case "call result two handles"
    {|pub fn main(): i32 {
    var [a, b] = pair()
    a.close()
    b.close()
    return 0
}
|};
  case "tuple literal handle forgotten"
    {|pub fn main(): i32 {
    var [a, b] = [make(), make()]
    a.close()
    return 0
}
|};
  case "record literal destructure"
    {|pub struct Holder {
    pub c: Conn,
    pub n: i32
}
pub fn main(): i32 {
    var Holder { c, n } = Holder { c: make(), n: 2 }
    c.close()
    return n
}
|};
  [%expect
    {|
    tuple literal handle then plain:
    ok
    tuple literal plain then handle:
    ok
    tuple literal two handles:
    ok
    call result two handles:
    ok
    tuple literal handle forgotten:
    E0501: `b` is never finished on the exit path. Finish this Conn exactly once using one of: `close(self: Conn): void`, or transfer it to the caller by returning it
    record literal destructure:
    ok
    |}]
