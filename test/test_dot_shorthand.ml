let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "target-typed member shorthand" =
  show "annotated variant"
    {|enum Color { Red, Green, Blue }
fn good(): Color { return .Green }
|};
  show "annotated method"
    {|struct Point { pub x: i32, pub y: i32 }
pub fn Point.make(x: i32, y: i32): Point { return Point { x: x, y: y } }
fn good(): Point {
    var p: Point = .make(1, 2)
    p = .make(3, 4)
    var q = Point.make(1, 1)
    q = .make(2, 2)
    return p
}
|};
  show "generic template local method inference"
    {|fn Box(T: type): type {
    return struct { value: T }
}
pub fn Box(T).make(T: type, value: T): Box(T) {
    const B = Box(T)
    return B { value: value }
}
pub fn Box(T).get(T: type, self: Box(T)): T {
    return self.value
}
fn never_called(T: type, value: T) {
    var items = Box(T).make(value)
    return items.get()
}
fn good(): i32 { return never_called(i32, 3) }
|};
  show "payload variant"
    {|enum Shape { Circle(radius: f64), Square }
fn good(): Shape { return .Circle(radius: 1.0) }
|};
  show "unannotated variant"
    {|enum Color { Red, Green, Blue }
fn bad(): void {
    var c = .Green
    _ = c
}
|};
  show "unknown variant"
    {|enum Color { Red, Green, Blue }
fn bad(): void {
    var c: Color = .Purple
    _ = c
}
|};
  show "method shorthand unannotated"
    {|struct Point { pub x: i32, pub y: i32 }
pub fn Point.make(x: i32, y: i32): Point { return Point { x: x, y: y } }
fn bad(): void {
    var p = .make(1, 2)
    _ = p
}
|};
  show "unknown member"
    {|struct Point { pub x: i32, pub y: i32 }
pub fn Point.make(x: i32, y: i32): Point { return Point { x: x, y: y } }
fn bad(): void {
    var p: Point = .mak(1, 2)
    _ = p
}
|};
  show "instance method"
    {|struct Point { pub x: i32, pub y: i32 }
pub fn Point.translated(self: Point, dx: i32): Point {
    return Point { x: self.x + dx, y: self.y }
}
fn bad(): void {
    var p: Point = .translated(1)
    _ = p
}
|};
  show "unknown shorthand"
    {|fn bad(): void {
    var x = .unknown_method()
    _ = x
}
|};
  [%expect
    {|
    annotated variant:
    ok
    annotated method:
    ok
    generic template local method inference:
    ok
    payload variant:
    ok
    unannotated variant:
    E0203: dot shorthand `.Green` needs an expected type: annotate the binding with the type whose member it is, for example `var p: Point = .Green(...)`, or write the type explicitly, for example `Point.Green(...)` or `List(i32).Green(...)`
    unknown variant:
    E0203: `Purple` is not a variant of Color
    method shorthand unannotated:
    E0203: dot shorthand `.make` needs an expected type: annotate the binding with the type whose member it is, for example `var p: Point = .make(...)`, or write the type explicitly, for example `Point.make(...)` or `List(i32).make(...)`
    unknown member:
    E0203: `mak` is not a member of Point. Did you mean `.make`?
    instance method:
    E0203: `.translated` is an instance method of Point, so shorthand cannot call it without a receiver value. Write `value.translated(...)` on a Point value
    unknown shorthand:
    E0203: dot shorthand `.unknown_method` needs an expected type: annotate the binding with the type whose member it is, for example `var p: Point = .unknown_method(...)`, or write the type explicitly, for example `Point.unknown_method(...)` or `List(i32).unknown_method(...)`
    |}]
