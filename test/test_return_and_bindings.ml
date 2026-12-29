let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "explicit return required" =
  show "implicit" {|fn main(): i32 { 42 }
|};
  show "missing some path"
    {|fn f(x: i32): i32 {
    if x > 0 { return 1 }
}
fn main(): i32 { return f(1) }
|};
  show "inferred from explicit returns"
    {|fn f() { return 42 }
fn main(): i32 { return f() }
|};
  show "no return is void" {|fn f() { }
fn main(): i32 { f()
    return 0 }
|};
  show "value control flow keeps implicit value"
    {|fn main(): i32 {
    const x = if true { 40 } else { 1 }
    const y = switch x {
        case 40 => { 2 }
        else => { 0 }
    }
    return x + y
}
|};
  show "discarded error last expression"
    {|enum(error) E { Bad }
fn fail(): void | E { return E.Bad }
fn main(): void { fail() }
|};
  [%expect
    {|
    implicit:
    E0314: `main` can finish without returning a value of type i32. Add `return ...` on every path that reaches the end. The last expression is not returned automatically; write `return` in front of it if that is the value you meant.
    missing some path:
    E0314: `f` can finish without returning a value of type i32. Add `return ...` on every path that reaches the end.
    inferred from explicit returns:
    ok
    no return is void:
    ok
    value control flow keeps implicit value:
    ok
    discarded error last expression:
    E0310: this value can be an error ((void | E)), and the last expression of a function body is not returned automatically, so the error would be silently dropped. Propagate it with `?`, handle it with `switch`, or write `return` in front of it, or change the return type to `(void | E)`
    |}]

let%expect_test "void and error main" =
  show "bare return void or error"
    {|const io = @import("io")
fn main(): void | io.IoError { return }
|};
  show "return void" {|fn main(): void { return void }
|};
  show "unknown error type single diagnostic"
    {|fn main(): void | IoError { return }
|};
  show "return void in value function" {|fn main(): i32 { return void }
|};
  show "bare return in value function" {|fn main(): i32 { return }
|};
  [%expect
    {|
    bare return void or error:
    ok
    return void:
    ok
    unknown error type single diagnostic:
    E0320: unknown type `IoError`
    return void in value function:
    E0300: return value: expected i32, found `void`. `void` means no value; return a real i32 value, or change the declared type to `void`
    bare return in value function:
    E0314: missing return value: this function returns i32, so `return` needs a value, for example `return ...` with                 a i32 after it
    |}]

let%expect_test "module destructuring and comptime assignment" =
  show "module destructuring usable"
    {|const [a, b] = [20, 22]
fn main(): i32 { return a + b }
|};
  show "comptime assign unknown"
    {|comptime const x = {
    y = 5
    1
}
fn main(): i32 { return x }
|};
  show "compound assign unknown" {|fn main(): i32 {
    x += 5
    return 0
}
|};
  [%expect
    {|
    module destructuring usable:
    ok
    comptime assign unknown:
    E0318: comptime const `x` cannot be computed at compile time: `y` has not been declared. Write `const y = ...` for a value that never changes, or `var y = ...` if it changes
    E0307: `y` has not been declared. Write `const y = ...` for a value that never changes, or `var y = ...` if it changes
    compound assign unknown:
    E0307: `x` has not been declared. Write `var x = ...` first if it needs to change, or `const x = ...` for a value that never changes
    |}]
