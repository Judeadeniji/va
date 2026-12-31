let show label source =
  let target = Va_base.Target.default in
  let diags =
    Va_driver.Driver_unused.unused_warnings target source
    @ Va_driver.Driver_lint.lint_warnings target source
  in
  print_endline (label ^ ":");
  List.iter
    (fun (d : Va_base.Diagnostic.t) -> print_endline (d.code ^ " " ^ d.message))
    diags;
  if diags = [] then print_endline "(none)"

let%expect_test "control-flow lint warnings" =
  show "unused local and type"
    {|struct Unused { pub x: i32 }
fn main(): i32 {
    var unused_local = 5
    var _intentional = 6
    return 1
}
|};
  [%expect
    {|
    unused local and type:
    W0001 unused type `Unused`
    W0001 unused variable `unused_local`
    |}];
  show "dead store self assignment constant identical"
    {|fn main(): i32 {
    var x = 1
    x = 2
    x = x
    if true {
        x = 3
        x = x + 1
    } else {
        x = 3
        x = x + 1
    }
    return x
}
|};
  [%expect
    {|
    dead store self assignment constant identical:
    W0004 the value assigned to `x` here is overwritten before it is ever read
    W0009 `x = x` assigns a variable to itself and does nothing
    W0005 this if condition is always true; remove the condition or fix it
    W0007 both branches of this `if` do the same thing; remove the condition or fix one branch
    |}];
  show "shadow redundant null loop defer arm"
    {|fn main(): i32 {
    var y: ?i32 = 4
    var total = 0
    if y != null {
        if y != null { total = total + 1 }
    }
    var shadow = 1
    if total > 0 {
        var shadow = 2
        total = total + shadow
    }
    while total < 100 {
    }
    for n in 0..3 {
        defer assert(n >= 0, "x")
        total = total + n
    }
    switch total {
    case 0..10 => { total = total + 1 }
    case 2..5 => { total = total + 2 }
    else => { total = total + 3 }
    }
    return total + shadow
}
|};
  [%expect
    {|
    shadow redundant null loop defer arm:
    W0005 `y` is already known to be non-null here, so this check is redundant
    W0006 `shadow` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `shadow`
    W0010 this loop cannot make progress: nothing in the body changes `total`, and there is no `break`, `return`, or call that could end it
    W0011 `defer` inside a loop registers one more deferred call on every iteration, and they all run when the function returns; move it out of the loop or use a block-scoped cleanup
    W0008 this switch arm can never match: an earlier arm already covers every value it matches
    |}];
  show "no false positives"
    {|comptime const feature = true
fn main(): i32 {
    var captured = 40
    var f = fn(): i32 { return captured }
    var total = 0
    for n in 0..3 {
        total = total + n
    }
    if feature { total = total + 1 }
    while total < 10 {
        total = total + 1
    }
    return f() + total
}
|};
  [%expect {|
    no false positives:
    (none)
    |}];
  show "allow suppresses"
    {|#[allow(unused, shadow)]
fn main(): i32 {
    var unused_local = 5
    var x = 1
    if x > 0 {
        var x = 2
        x = x + 1
    }
    return x
}
|};
  [%expect {|
    allow suppresses:
    (none)
    |}]
