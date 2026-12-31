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

let show_cast label source =
  let target = Va_base.Target.default in
  let hir = Va_hir.lower_module ~target ~name:"main" source in
  print_endline (label ^ ":");
  match hir with
  | Ok m ->
      List.iter
        (fun (d : Va_base.Diagnostic.t) ->
          print_endline (d.code ^ " " ^ d.message))
        m.Va_hir.Hir.mwarnings;
      if m.Va_hir.Hir.mwarnings = [] then print_endline "(none)"
  | Error diags ->
      List.iter
        (fun (d : Va_base.Diagnostic.t) ->
          print_endline (d.code ^ " " ^ d.message))
        diags

let%expect_test "redundant cast warning" =
  show_cast "flagged"
    {|type MyInt = i64
fn main(): i32 {
    var x: i64 = 5
    var a = i64(x)
    var b = MyInt(x)
    var c = i64(i64(x))
    return i32(a + b + c)
}
|};
  [%expect
    {|
    flagged:
    W0012 redundant cast: this value already has type `i64`, so the cast does nothing; remove it
    W0012 redundant cast: this value already has type `MyInt`, so the cast does nothing; remove it
    W0012 redundant cast: this value already has type `i64`, so the cast does nothing; remove it
    W0012 redundant cast: this value already has type `i64`, so the cast does nothing; remove it
    |}];
  show_cast "not flagged"
    {|enum Color: i32 { Red = 1, Green = 2 }
type ConstBytes = []const u8
fn widen(T: type, x: T): T { return T(x) }
#[allow(redundant_cast)]
fn quiet(x: i64): i64 { return i64(x) }
fn main(): i32 {
    var c: Color = Color.Red
    var n = i32(c)
    var back = Color(n)
    var buf: [3]u8 = [1, 2, 3]
    var s: []u8 = buf[0..3]
    var cs = ConstBytes(s)
    var trunc = u8(300)
    var pinned = i32(5)
    var wide: i64 = 9
    var narrow = i32(wide)
    return n + i32(back) + i32(cs[0]) + i32(trunc) + pinned + narrow + i32(widen(i64, wide)) + i32(quiet(wide))
}
|};
  [%expect {|
    not flagged:
    (none)
    |}]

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

let show_config label entries cli source =
  let config =
    Va_driver.Driver_lint_config.apply_cli
      (Va_driver.Driver_lint_config.of_manifest entries)
      cli
  in
  let diags =
    Va_driver.Driver_lint.lint_source config Va_base.Target.default source
  in
  print_endline (label ^ ":");
  List.iter
    (fun (d : Va_base.Diagnostic.t) ->
      print_endline
        ((match d.severity with
           | Va_base.Diagnostic.Error -> "error "
           | _ -> "warning ")
        ^ d.code ^ " " ^ d.message
        ^
        match d.fix with
        | Some f -> " [fix: " ^ f.fix_title ^ "]"
        | None -> ""))
    diags;
  if diags = [] then print_endline "(none)"

let naming_source =
  {|const maxCount = 3
const MAX_COUNT = 4
const fmt = @import("fmt")
pub const Bytes = List(u8)
struct point { pub XCoord: i32, pub y_coord: i32 }
enum color { brightRed, Blue }
type myInt = i64
extern "c" fn PutChar(C: i32): i32
fn List(T: type): type { return T }
fn BadName(MyParam: i32): i32 {
    var MyVar = MyParam
    const localConst = 1
    return MyVar + localConst
}
fn main(): i32 { return BadName(maxCount) + MAX_COUNT }
|}

let%expect_test "naming is opt-in only" =
  show_config "default off" [] [] naming_source;
  [%expect
    {|
    default off:
    warning W0001 unused import `fmt`
    warning W0001 unused type `point`
    warning W0001 unused type `color`
    warning W0001 unused type `myInt`
    |}];
  show_config "manifest warn"
    [ ("naming", Va_base.Lint_family.Warn) ]
    [] naming_source;
  [%expect
    {|
    manifest warn:
    warning W0013 constant `maxCount` should be SCREAMING_SNAKE_CASE
    warning W0001 unused import `fmt`
    warning W0001 unused type `point`
    warning W0013 type `point` should be CamelCase
    warning W0013 field `XCoord` should be snake_case
    warning W0001 unused type `color`
    warning W0013 type `color` should be CamelCase
    warning W0013 variant `brightRed` should be CamelCase
    warning W0001 unused type `myInt`
    warning W0013 type `myInt` should be CamelCase
    warning W0013 function `BadName` should be snake_case
    warning W0013 parameter `MyParam` should be snake_case
    warning W0013 variable `MyVar` should be snake_case
    warning W0013 constant `localConst` should be SCREAMING_SNAKE_CASE
    |}];
  show_config "cli deny overrides manifest allow"
    [ ("naming", Va_base.Lint_family.Allow) ]
    [ "deny-naming" ]
    "fn BadName(): i32 { return 0 }\nfn main(): i32 { return BadName() }\n";
  [%expect
    {|
    cli deny overrides manifest allow:
    error W0013 function `BadName` should be snake_case
    |}];
  show_config "cli allow overrides manifest deny"
    [ ("naming", Va_base.Lint_family.Deny) ]
    [ "no-naming" ]
    "fn BadName(): i32 { return 0 }\nfn main(): i32 { return BadName() }\n";
  [%expect {|
    cli allow overrides manifest deny:
    (none)
    |}]

let%expect_test "lint levels and group order" =
  let source =
    "fn main(): i32 {\n\
    \    var unused_local = 5\n\
    \    var x = 1\n\
    \    if x > 0 {\n\
    \        var x = 2\n\
    \        x = x + 1\n\
    \    }\n\
    \    return x\n\
     }\n"
  in
  show_config "group allow then specific warn"
    [
      ("lint", Va_base.Lint_family.Allow); ("shadow", Va_base.Lint_family.Warn);
    ]
    [] source;
  [%expect
    {|
    group allow then specific warn:
    warning W0006 `x` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `x`
    |}];
  show_config "specific warn then group allow"
    [
      ("shadow", Va_base.Lint_family.Warn); ("lint", Va_base.Lint_family.Allow);
    ]
    [] source;
  [%expect {|
    specific warn then group allow:
    (none)
    |}];
  show_config "deny unused" [ ("unused", Va_base.Lint_family.Deny) ] [] source;
  [%expect
    {|
    deny unused:
    error W0001 unused variable `unused_local`
    warning W0006 `x` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `x`
    |}]

let%expect_test "allow bookkeeping" =
  show_config "unknown and unused allow" [] []
    "#[allow(bogus_family)]\nfn main(): i32 { return 0 }\n";
  [%expect
    {|
    unknown and unused allow:
    error E0323 unknown lint family `bogus_family` in #[allow(...)]; known families are: lint, unused, deprecated, legacy_method, dead_store, constant_condition, shadow, identical_branches, unreachable_arm, self_assignment, loop_progress, defer_in_loop, redundant_cast, naming, unused_allow, unreachable
    |}];
  show_config "unused allow has fix" [] []
    "#[allow(shadow)]\nfn main(): i32 { return 0 }\n";
  [%expect
    {|
    unused allow has fix:
    warning W0014 unused #[allow(shadow)]: it suppresses nothing here, so it only hides future warnings; remove it [fix: Remove unused #[allow(shadow)]]
    |}];
  show_config "used allow is quiet" [] []
    "#[allow(unused, shadow)]\n\
     fn main(): i32 {\n\
    \    var unused_local = 5\n\
    \    var x = 1\n\
    \    if x > 0 {\n\
    \        var x = 2\n\
    \        x = x + 1\n\
    \    }\n\
    \    return x\n\
     }\n";
  [%expect {|
    used allow is quiet:
    (none)
    |}];
  show_config "forbid cannot be locally allowed"
    [ ("shadow", Va_base.Lint_family.Forbid) ]
    []
    "#[allow(shadow)]\n\
     fn main(): i32 {\n\
    \    var x = 1\n\
    \    if x > 0 {\n\
    \        var x = 2\n\
    \        x = x + 1\n\
    \    }\n\
    \    return x\n\
     }\n";
  [%expect
    {|
    forbid cannot be locally allowed:
    error E0323 #[allow(shadow)] cannot lower `shadow`: the package forbids it, and a local allow cannot override forbid. Remove the allow and fix the code, or change the level in va.toml
    error W0006 `x` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `x`
    |}];
  show_config "allow of config-allowed family is unused"
    [ ("shadow", Va_base.Lint_family.Allow) ]
    []
    "#[allow(shadow)]\n\
     fn main(): i32 {\n\
    \    var x = 1\n\
    \    if x > 0 {\n\
    \        var x = 2\n\
    \        x = x + 1\n\
    \    }\n\
    \    return x\n\
     }\n";
  [%expect
    {|
    allow of config-allowed family is unused:
    warning W0014 unused #[allow(shadow)]: it suppresses nothing here, so it only hides future warnings; remove it [fix: Remove unused #[allow(shadow)]]
    |}]

let%expect_test "fix payloads" =
  show_config "self assignment" [] []
    "fn main(): i32 {\n    var x = 1\n    x = x\n    return x\n}\n";
  [%expect
    {|
    self assignment:
    warning W0009 `x = x` assigns a variable to itself and does nothing [fix: Remove self-assignment]
    |}]
