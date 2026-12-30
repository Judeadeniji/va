let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "leading-dot shorthand is enum variants only" =
  show "annotated variant"
    {|enum Color { Red, Green, Blue }
fn good(): Color { return .Green }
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
  show "method shorthand annotated"
    {|struct Point { x: i32, y: i32 }
pub fn Point.make(x: i32, y: i32): Point { return Point { x: x, y: y } }
fn bad(): void {
    var p: Point = .make(1, 2)
    _ = p
}
|};
  show "method shorthand unannotated"
    {|struct Point { x: i32, y: i32 }
pub fn Point.make(x: i32, y: i32): Point { return Point { x: x, y: y } }
fn bad(): void {
    var p = .make(1, 2)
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
    unannotated variant:
    E0203: dot shorthand `.Green` needs an expected enum type: leading-dot shorthand is only for enum variants, so annotate the binding with the enum type or write the type explicitly, for example `Color.Green` for a variant or `List(i32).Green(...)` for a method
    unknown variant:
    E0203: `Purple` is not a variant of Color
    method shorthand annotated:
    E0203: dot shorthand `.make` needs an expected enum type: leading-dot shorthand is only for enum variants, so annotate the binding with the enum type or write the type explicitly, for example `Color.make` for a variant or `List(i32).make(...)` for a method
    method shorthand unannotated:
    E0203: dot shorthand `.make` needs an expected enum type: leading-dot shorthand is only for enum variants, so annotate the binding with the enum type or write the type explicitly, for example `Color.make` for a variant or `List(i32).make(...)` for a method
    unknown shorthand:
    E0203: dot shorthand `.unknown_method` needs an expected enum type: leading-dot shorthand is only for enum variants, so annotate the binding with the enum type or write the type explicitly, for example `Color.unknown_method` for a variant or `List(i32).unknown_method(...)` for a method
    |}]
