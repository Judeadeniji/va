let show label source =
  let target = Va_base.Target.default in
  let diags =
    Va_driver.Driver_unused.unused_warnings target source
    @ Va_driver.Driver_lint.lint_warnings target source
  in
  print_endline (label ^ ":");
  List.iter
    (fun (d : Va_base.Diagnostic.t) ->
      print_endline
        (Va_base.Diagnostic.severity_string d.severity
        ^ " " ^ d.code ^ " " ^ d.message))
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
          print_endline
            (Va_base.Diagnostic.severity_string d.severity
            ^ " " ^ d.code ^ " " ^ d.message))
        m.Va_hir.Hir.mwarnings;
      if m.Va_hir.Hir.mwarnings = [] then print_endline "(none)"
  | Error diags ->
      List.iter
        (fun (d : Va_base.Diagnostic.t) ->
          print_endline
            (Va_base.Diagnostic.severity_string d.severity
            ^ " " ^ d.code ^ " " ^ d.message))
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
    error W0012 redundant cast: this value already has type `i64`, so the cast does nothing; remove it
    error W0012 redundant cast: this value already has type `MyInt`, so the cast does nothing; remove it
    error W0012 redundant cast: this value already has type `i64`, so the cast does nothing; remove it
    error W0012 redundant cast: this value already has type `i64`, so the cast does nothing; remove it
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
    {|struct Unused { x: i32 }
fn main(): i32 {
    var unused_local = 5
    var _intentional = 6
    return 1
}
|};
  [%expect
    {|
    unused local and type:
    error W0001 unused type `Unused`
    error W0001 unused variable `unused_local`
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
    error W0004 the value assigned to `x` here is overwritten before it is ever read
    error W0009 `x = x` assigns a variable to itself and does nothing
    error W0005 this if condition is always true; remove the condition or fix it
    warning W0007 both branches of this `if` do the same thing; remove the condition or fix one branch
    |}];
  show "shadow redundant null loop defer arm"
    {|fn main(): i32 {
    const y: ?i32 = 4
    var total = 0
    if y != null {
        if y != null { total = total + 1 } else { total = total + 2 }
    }
    const shadow = 1
    if total > 0 {
        const shadow = 2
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
    error W0005 `y` is already known to be non-null here, so this check is redundant
    warning W0006 `shadow` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `shadow`
    warning W0010 this loop cannot make progress: nothing in the body changes `total`, and there is no `break`, `return`, or call that could end it
    warning W0018 this loop block is empty; remove it or write the code it was meant to hold
    warning W0011 `defer` inside a loop registers one more deferred call on every iteration, and they all run when the function returns; move it out of the loop or use a block-scoped cleanup
    warning W0008 this switch arm can never match: an earlier arm already covers every value it matches
    |}];
  show "no false positives"
    {|comptime const feature = true
fn main(): i32 {
    const captured = 40
    const f = fn(): i32 { return captured }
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
    x = x + 1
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
    error W0001 unused import `fmt`
    error W0001 unused type `point`
    error W0001 unused type `color`
    error W0001 unused type `myInt`
    warning W0022 `MyVar` is declared with `var` but never changed; use `const` so readers know it stays put [fix: Change `var` to `const`]
    |}];
  show_config "manifest warn"
    [ ("naming", Va_base.Lint_family.Warn) ]
    [] naming_source;
  [%expect
    {|
    manifest warn:
    warning W0027 constant `maxCount` should be SCREAMING_SNAKE_CASE
    error W0001 unused import `fmt`
    error W0001 unused type `point`
    warning W0027 type `point` should be CamelCase
    warning W0027 field `XCoord` should be snake_case
    error W0001 unused type `color`
    warning W0027 type `color` should be CamelCase
    warning W0027 variant `brightRed` should be CamelCase
    error W0001 unused type `myInt`
    warning W0027 type `myInt` should be CamelCase
    warning W0027 function `BadName` should be snake_case
    warning W0027 parameter `MyParam` should be snake_case
    warning W0022 `MyVar` is declared with `var` but never changed; use `const` so readers know it stays put [fix: Change `var` to `const`]
    warning W0027 variable `MyVar` should be snake_case
    warning W0027 constant `localConst` should be SCREAMING_SNAKE_CASE
    |}];
  show_config "cli deny overrides manifest allow"
    [ ("naming", Va_base.Lint_family.Allow) ]
    [ "deny-naming" ]
    "fn BadName(): i32 { return 0 }\nfn main(): i32 { return BadName() }\n";
  [%expect
    {|
    cli deny overrides manifest allow:
    error W0027 function `BadName` should be snake_case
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
    warning W0022 `x` is declared with `var` but never changed; use `const` so readers know it stays put [fix: Change `var` to `const`]
    warning W0006 `x` shadows an outer binding with the same name; rename one of them so reads cannot be mistaken for the outer `x`
    |}]

let%expect_test "allow bookkeeping" =
  show_config "unknown and unused allow" [] []
    "#[allow(bogus_family)]\nfn main(): i32 { return 0 }\n";
  [%expect
    {|
    unknown and unused allow:
    error E0323 unknown lint family `bogus_family` in #[allow(...)]; known families are: lint, unused, deprecated, legacy_method, dead_store, constant_condition, shadow, identical_branches, unreachable_arm, self_assignment, loop_progress, defer_in_loop, redundant_cast, self_comparison, duplicate_condition, identity_operation, discarded_result, float_equality, empty_block, needless_return, redundant_else, collapsible_if, needless_var, redundant_annotation, redundant_pub, unnecessary_unsafe, inline_import, naming, unused_allow, unreachable
    |}];
  show_config "unused allow has fix" [] []
    "#[allow(shadow)]\nfn main(): i32 { return 0 }\n";
  [%expect
    {|
    unused allow has fix:
    warning W0028 unused #[allow(shadow)]: it suppresses nothing here, so it only hides future warnings; remove it [fix: Remove unused #[allow(shadow)]]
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
  [%expect
    {|
    used allow is quiet:
    warning W0022 `x` is declared with `var` but never changed; use `const` so readers know it stays put [fix: Change `var` to `const`]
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
    warning W0022 `x` is declared with `var` but never changed; use `const` so readers know it stays put [fix: Change `var` to `const`]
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
    warning W0028 unused #[allow(shadow)]: it suppresses nothing here, so it only hides future warnings; remove it [fix: Remove unused #[allow(shadow)]]
    warning W0022 `x` is declared with `var` but never changed; use `const` so readers know it stays put [fix: Change `var` to `const`]
    |}]

let%expect_test "fix payloads" =
  show_config "self assignment" [] []
    "fn main(): i32 {\n    var x = 1\n    x = x\n    return x\n}\n";
  [%expect
    {|
    self assignment:
    error W0009 `x = x` assigns a variable to itself and does nothing [fix: Remove self-assignment]
    |}]

let%expect_test "expression lint warnings" =
  show "self duplicate identity float discarded"
    {|const math = @import("math")
fn main(): i32 {
    const x: i64 = 5
    const f = 1.5
    const b = true
    var total = 0
    if x == x { total = total + 1 }
    if x < x { total = total + 1 }
    if f != f { total = total + 1 }
    if x > 0 && x > 0 { total = total + 1 }
    if b == true { total = total + 1 }
    if !!b { total = total + 1 }
    total = x * 1
    if f == 1.5 { total = total + 1 }
    if f == 0.0 { total = total + 1 }
    math.sqrt(f)
    x + 1
    return total
}
|};
  [%expect
    {|
    self duplicate identity float discarded:
    error W0013 this compares a value with itself, so it is always true unless the value is NaN; if this is a NaN test write `x != x` or use `math.is_nan(x)`, otherwise fix one side
    error W0013 this compares a value with itself, so it is always false; fix one side of the comparison
    error W0014 this condition operand is repeated, so checking it again cannot change the outcome; remove the duplicate or fix it
    warning W0015 comparing a bool with a bool literal does nothing; use the value directly
    warning W0015 double negation `!!x` does nothing; use the value directly
    warning W0015 multiplying by 1 does nothing; remove it
    warning W0017 comparing floats for exact equality is fragile because most decimal values and results are rounded; compare against a tolerance, or use `math.is_nan(x)` for a NaN test
    warning W0016 the result of this call is discarded and the call has no other effect; use the value or remove the call
    warning W0016 this expression is evaluated and its value is discarded; use the value or remove the expression
    |}];
  show "identity exemptions"
    {|fn main(): i32 {
    const f = 1.5
    const x = 3
    var total = i32(f + 0.0) + i32(f + 0)
    total = total + x
    if x != x { total = total + 1 }
    return total
}
|};
  [%expect {|
    identity exemptions:
    (none)
    |}]

let%expect_test "structural lint warnings" =
  show "empty else collapsible var annotation unsafe import pub"
    {|struct Hidden { x: i32 }
fn quiet(): void {
    return
}
fn main(): i32 {
    var total = 0
    var never_changed = 3
    const annotated: i32 = 7
    total = total + never_changed + annotated
    if total > 100 {
    } else {
        total = total + 1
    }
    if total > 0 {
        if total > 1 { total = total + 1 }
    }
    if total > 0 {
        return total
    } else {
        total = total + 2
    }
    unsafe { total = total + 1 }
    const inner = @import("io")
    _ = inner
    const h = Hidden { x: 1 }
    pub fn local_helper(): i32 { return 1 }
    quiet()
    return total + h.x
}
|};
  [%expect
    {|
    empty else collapsible var annotation unsafe import pub:
    warning W0019 this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
    warning W0022 `never_changed` is declared with `var` but never changed; use `const` so readers know it stays put
    warning W0023 this type annotation only repeats what the initializer already says; remove it
    warning W0018 this if block is empty; remove it or write the code it was meant to hold
    warning W0021 this `if` only contains another `if`; combine the conditions with `&&`
    warning W0020 the branch above always leaves, so this `else` is not needed; move its code after the `if` and drop the `else`
    warning W0025 nothing in this `unsafe` block needs `unsafe`; remove it so the genuinely unsafe code stands out
    warning W0026 this import is inside a function or block; move it to the top of the file so the module's dependencies are visible in one place
    warning W0024 `pub` on a declaration inside a function does nothing, because nothing outside the function can name it; remove `pub`
    |}];
  show "needless return messages"
    {|fn pure(): void {
    return
}
fn fallible(x: bool): void | error {
    if x { return SomeError }
    return
}
fn main(): void | error {
    pure()
    fallible(false)?
}
|};
  [%expect
    {|
    needless return messages:
    warning W0019 this `return` is the last statement of a function that returns nothing, so it does nothing; remove it
    warning W0019 this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    |}];
  show "needless var silent for address of field and slice"
    {|struct State { lock_word: i32 }
fn lock(p: *i32): void { _ = p }
fn main(): i32 {
    var state: *State = unsafe { @ptr_cast(0) }
    lock(&state.lock_word)
    var buf: [4]u8
    const view = buf[0..2]
    return state.lock_word + view.len
}
|};
  [%expect
    {|
    needless var silent for address of field and slice:
    (none)
    |}];
  show "allow new families"
    {|#[allow(self_comparison, needless_var, inline_import)]
fn main(): i32 {
    var x = 5
    if x == x { return x }
    const inner = @import("io")
    _ = inner
    return x
}
|};
  [%expect {|
    allow new families:
    (none)
    |}]

let%expect_test "new family fix payloads and levels" =
  show_config "identity" [] []
    "fn main(): i32 {\n    const x = 5\n    return x * 1\n}\n";
  [%expect
    {|
    identity:
    warning W0015 multiplying by 1 does nothing; remove it [fix: Remove identity operation]
    |}];
  show_config "needless var" [] []
    "fn main(): i32 {\n    var x = 5\n    return x\n}\n";
  [%expect
    {|
    needless var:
    warning W0022 `x` is declared with `var` but never changed; use `const` so readers know it stays put [fix: Change `var` to `const`]
    |}];
  show_config "unnecessary unsafe" [] []
    "fn main(): i32 {\n    return unsafe { 5 }\n}\n";
  [%expect
    {|
    unnecessary unsafe:
    warning W0025 nothing in this `unsafe` block needs `unsafe`; remove it so the genuinely unsafe code stands out [fix: Remove unnecessary `unsafe`]
    |}];
  show_config "self comparison lowered"
    [ ("self_comparison", Va_base.Lint_family.Warn) ]
    []
    "fn main(): i32 {\n\
    \    const x = 5\n\
    \    if x == x { return 1 }\n\
    \    return 0\n\
     }\n";
  [%expect
    {|
    self comparison lowered:
    warning W0013 this compares a value with itself, so it is always true unless the value is NaN; if this is a NaN test write `x != x` or use `math.is_nan(x)`, otherwise fix one side
    |}];
  show_config "needless var denied by flag" [] [ "deny-needless_var" ]
    "fn main(): i32 {\n    var x = 5\n    return x\n}\n";
  [%expect
    {|
    needless var denied by flag:
    error W0022 `x` is declared with `var` but never changed; use `const` so readers know it stays put [fix: Change `var` to `const`]
    |}]
