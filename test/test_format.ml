(* AST formatter (D-SYN-8): canonical output, comment preservation,
   100-column wrapping, and idempotence. *)

let format source =
  match Va_syntax.Format.format_source Va_base.Target.default source with
  | Ok formatted -> formatted
  | Error _ -> "<invalid>\n"

let print_format source = print_string (format source)

let check_idempotent source =
  let once = format source in
  let twice = format once in
  if once = twice then print_endline "idempotent"
  else (
    print_endline "NOT IDEMPOTENT, first:";
    print_string once;
    print_endline "second:";
    print_string twice)

let%expect_test "declarations and spacing" =
  print_format
    {|// header
/// Adds things.
#[inline]
pub fn add(a:i32,b:i32):i32{return a+b} // trailing
struct Point{x:f64,y:f64}
enum Shape{Circle(radius:f64),Empty}
fn main():i32{
var p=Point{x:1,y:2}
return if p.x>0{return 1}else{return 0}
}
|};
  [%expect
    {|
    // header
    /// Adds things.
    #[inline]
    pub fn add(a: i32, b: i32): i32 {
        return a + b
    } // trailing
    struct Point {
        x: f64
        y: f64
    }
    enum Shape {
        Circle(radius: f64),
        Empty,
    }
    fn main(): i32 {
        var p = Point { x: 1, y: 2 }
        return if p.x > 0 { return 1 } else { return 0 }
    }
    |}]

let%expect_test "comments everywhere" =
  print_format
    {|fn f( /* before param */ a: i32, // after param
    b: i32 /* before close */ ): i32 {
    // own line
    const x = a + /* mid expr */ b // trailing

    return switch x {
    /// doc before arm
    case 1 { return 1 } // arm trailing
    else { return 0 }
    }
    // before close brace
}
struct S {
    /// field doc
    x: i32, // field trailing
    y: i32
}
fn empty() { /* only comment */ }
|};
  [%expect
    {|
    fn f(
        /* before param */ a: i32, // after param
        b: i32, /* before close */
    ): i32 {
        // own line
        const x = a + /* mid expr */ b // trailing

        return switch x {
            /// doc before arm
            case 1 { return 1 } // arm trailing
            else { return 0 }
        }
        // before close brace
    }
    struct S {
        /// field doc
        x: i32 // field trailing
        y: i32
    }
    fn empty() {
        /* only comment */
    }
    |}]

let%expect_test "wrapping at 100 columns" =
  print_format
    {|fn configure(alpha: i32, beta: i32, gamma: i32, delta: i32, epsilon: i32, zeta: i32, eta: i32): i32 {
    return alpha
}
fn main(): i32 {
    const result = configure(first_argument_value, second_argument_value, third_argument_value, fourth_value, fifth)
    const total = some_long_variable_name + another_long_variable_name + yet_another_long_name + final_long_variable_name_here
    const rec = SomeRecord { first_field: first_value, second_field: second_value, third_field: third_value_here }
    return result
}
|};
  [%expect
    {|
    fn configure(
        alpha: i32,
        beta: i32,
        gamma: i32,
        delta: i32,
        epsilon: i32,
        zeta: i32,
        eta: i32,
    ): i32 {
        return alpha
    }
    fn main(): i32 {
        const result = configure(
            first_argument_value,
            second_argument_value,
            third_argument_value,
            fourth_value,
            fifth,
        )
        const total = some_long_variable_name + another_long_variable_name + yet_another_long_name +
            final_long_variable_name_here
        const rec = SomeRecord { first_field: first_value,
            second_field: second_value,
            third_field: third_value_here,
        }
        return result
    }
    |}]

let%expect_test "literals verbatim" =
  print_format
    {|const s = "not // a comment"
const r = r"raw \n /* x */"
const c = '\''
const t = ```
  Hello, {name}!
  // not a comment
  ```
fn main(): i32 { return 0 }
|};
  [%expect
    {|
    const s = "not // a comment"
    const r = r"raw \n /* x */"
    const c = '\''
    const t = ```
      Hello, {name}!
      // not a comment
      ```
    fn main(): i32 {
        return 0
    }
    |}]

let%expect_test "types and precedence" =
  print_format
    {|type Callback = fn(x: i32): i32 | error
type UnionFn = (fn(): i32) | null
type OptUnion = ?(i32 | str)
struct Config {
    retries?: u32
    handle: thread.JoinHandle(i32)
    name: [*:0]u8
    return lit: "red" | 42 | -1 | true | null
}
fn f(a: i32, b: i32): i32 {
    const v = (a + b) * (a - b)
    const w = a - (b - a)
    const q = - -a
    const n = (if a > 0 { 1 } else { 2 }) + 3
    return v
}
|};
  [%expect {| <invalid> |}]

let%expect_test "control flow" =
  print_format
    {|fn main(): i32 {
    var total: i32 = 0
    :outer for i in 0..10 {
        if i == 3 { continue :outer }
        total += i
    }
    const maybe: ?i32 = 41
    if (maybe) |v| { total += v }
    thread.scope {
        work()
    }
    defer cleanup()
    const v = may_fail()?
    return total
}
|};
  [%expect
    {|
    fn main(): i32 {
        var total: i32 = 0
        :outer for i in 0..10 {
            if i == 3 { continue :outer }
            total += i
        }
        const maybe: ?i32 = 41
        if (maybe) |v| { total += v }
        thread.scope { work() }
        defer cleanup()
        const v = may_fail()?
        return total
    }
    |}]

let%expect_test "shebang and blank lines" =
  print_format "#!/usr/bin/env va\n\n\nfn a() {}\n\n\nfn b() {}\n";
  [%expect {|
    #!/usr/bin/env va
    fn a() {}

    fn b() {}
    |}]

let%expect_test "invalid syntax and extern callback field" =
  print_format "fn broken( {\n";
  [%expect {| <invalid> |}];
  print_format "struct Ops { cmp: extern \"c\" fn(a: i32): i32 }\n";
  [%expect
    {|
    struct Ops {
        cmp: extern "c" fn(a: i32): i32
    }
    |}]

let%expect_test "idempotence" =
  check_idempotent
    {|// c
fn f(a:i32):i32{return if a>0{return a}else{return -a}}
const t = ```
raw // text
```
|};
  [%expect {| idempotent |}];
  check_idempotent
    {|enum Shape { Circle(radius: i32), Empty }
fn classify(s: Shape): i32 {
    return switch s {
    case Shape.Circle => |r| { r * 2 }
    case Shape.Empty { 0 }
    }
}
|};
  [%expect {| idempotent |}]

let%expect_test "extern callback, pub test, empty record" =
  print_format
    {|type Cb = extern "c" fn(x: i32): i32
struct S { return cb: extern "c" fn(x: i32): i32, pub n: i32 }
pub test "t" { const x = 1 }
fn main(): i32 {
    const r = {}
    return 42
}
|};
  [%expect {| <invalid> |}]

let%expect_test "type function struct return keeps struct keyword" =
  (* Regression: [return struct { ... }] used to format to
     [return { ... }], a block, corrupting stdlib/mem and
     stdlib/collections. A bare record type in type position stays
     bare. *)
  print_format
    {|fn Pair(T: type): type { return struct { pub first: T, pub second: T } }
fn List(T: type): type {
return struct {
pub items: []T,
pub len: usize,
}
}
fn f(x: { a: i32, b: i32 }): i32 { return x.a + x.b }
|};
  [%expect
    {|
    fn Pair(T: type): type {
        return struct { pub first: T, pub second: T }
    }
    fn List(T: type): type {
        return struct { pub items: []T, pub len: usize }
    }
    fn f(x: { a: i32, b: i32 }): i32 {
        return x.a + x.b
    }
    |}];
  check_idempotent
    {|fn Pair(T: type): type { return struct { pub first: T, pub second: T } }
fn is_pow2(n: usize): bool { return n != 0 && (n & (n - 1)) == 0 }
fn align_up(value: usize, align: usize): usize {
    return (value +% (align -% 1)) & ~(align -% 1)
}
|};
  [%expect {| idempotent |}]

let%expect_test "module doc blank line is preserved" =
  (* The blank line after a top-of-file doc block makes it a module
     doc; formatting must not delete it and reattach the docs to the
     first declaration. A doc block touching its declaration stays
     attached, and a module doc followed by the declaration's own doc
     block keeps the separation between them. *)
  print_format
    {|/// Module docs.
/// More module docs.

const x = 1

/// Decl docs.
fn main(): i32 { return x }
|};
  [%expect
    {|
    /// Module docs.
    /// More module docs.

    const x = 1

    /// Decl docs.
    fn main(): i32 {
        return x
    }
    |}];
  print_format {|/// Module docs.

/// Decl docs.
fn main(): i32 { return 0 }
|};
  [%expect
    {|
    /// Module docs.

    /// Decl docs.
    fn main(): i32 {
        return 0
    }
    |}];
  check_idempotent
    {|/** Module block doc. */

#[deprecated]
/// Decl docs.
fn old(): i32 { return 1 }
fn main(): i32 { return old() }
|};
  [%expect {| idempotent |}]
