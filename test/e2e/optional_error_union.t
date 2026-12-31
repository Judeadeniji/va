A plain value reaching an optional error union (?T | E) is a
success, not an error: coercion composes through the optional.
Covers str, int, struct, empty struct, slice, alias, nested
optional, pointer, argument, assignment, field, array element,
widening T | E to ?T | E, error propagation keeping its tag, and
equality against values, null, and error variants, in every
optimize mode. Exit 42 means every check passed.

  $ cat > main.va <<'EOF'
  > const fmt = @import("fmt")
  > enum(error) E { First, Second }
  > struct Pt { pub x: i32, pub y: i32 }
  > struct Empty { }
  > struct Holder { pub v: ?i32 | E }
  > type MaybeInt = ?i32
  > type Result = ?str | E
  > type Elem = ?i32 | E
  > 
  > fn f_str(n: i32): ?str | E { if n == 0 { return null } if n == 1 { return "hi" } return E.Second }
  > fn f_int(n: i32): ?i32 | E { if n == 0 { return null } if n == 1 { return 41 } return E.Second }
  > fn f_pt(n: i32): ?Pt | E { if n == 0 { return null } if n == 1 { return Pt { x: 3, y: 4 } } return E.Second }
  > fn f_empty(n: i32): ?Empty | E { if n == 0 { return null } if n == 1 { return Empty { } } return E.Second }
  > fn f_slice(n: i32): ?[]const u8 | E { if n == 0 { return null } if n == 1 { return "hi" } return E.Second }
  > fn f_alias(n: i32): MaybeInt | E { if n == 0 { return null } if n == 1 { return 41 } return E.Second }
  > fn f_result(n: i32): Result { if n == 0 { return null } if n == 1 { return "hi" } return E.Second }
  > fn f_universal(n: i32): ?i32 | error { if n == 0 { return null } if n == 1 { return 41 } return E.Second }
  > fn f_nested(n: i32): ??i32 | E { if n == 0 { return null } if n == 1 { return 41 } return E.Second }
  > fn f_ptr(n: i32, p: *i32): ?*i32 | E { if n == 0 { return null } if n == 1 { return p } return E.Second }
  > fn take(v: ?i32 | E): i32 { if @is_error(v) { return 9 } if v == null { return 7 } return v.? }
  > fn widen(v: i32 | E): ?i32 | E { return v }
  > fn prop(): str | E {
  >     _ = f_int(2)?
  >     return "ok"
  > }
  > 
  > 
  > fn str_ok(): bool {
  >     const v = f_str(1)
  >     if @is_error(v) { return false }
  >     return v.? == "hi"
  > }
  > fn int_ok(): bool {
  >     const v = f_int(1)
  >     if @is_error(v) { return false }
  >     return v.? == 41
  > }
  > fn pt_ok(): bool {
  >     const v = f_pt(1)
  >     if @is_error(v) { return false }
  >     return v.?.x == 3
  > }
  > fn slice_ok(): bool {
  >     const v = f_slice(1)
  >     if @is_error(v) { return false }
  >     return v.?.len == 2
  > }
  > fn alias_ok(): bool {
  >     const v = f_alias(1)
  >     if @is_error(v) { return false }
  >     return v.? == 41
  > }
  > fn result_ok(): bool {
  >     const v = f_result(1)
  >     if @is_error(v) { return false }
  >     return v.? == "hi"
  > }
  > fn check(name: str, ok: bool): i32 {
  >     if ok { return 0 }
  >     _ = fmt.println("FAIL {}", [name])
  >     return 1
  > }
  > 
  > fn main(): i32 {
  >     var fails = 0
  >     var x: i32 = 41
  >     fails += check("str val", str_ok())
  >     fails += check("str null", !@is_error(f_str(0)) && f_str(0) == null)
  >     fails += check("str err", @is_error(f_str(2)))
  >     fails += check("int val", int_ok())
  >     fails += check("pt val", pt_ok())
  >     fails += check("empty val", !@is_error(f_empty(1)))
  >     fails += check("empty null", !@is_error(f_empty(0)) && f_empty(0) == null)
  >     fails += check("slice val", slice_ok())
  >     fails += check("alias val", alias_ok())
  >     fails += check("result val", result_ok())
  >     fails += check("universal val", !@is_error(f_universal(1)))
  >     fails += check("universal err", @is_error(f_universal(2)))
  >     fails += check("nested val", !@is_error(f_nested(1)))
  >     fails += check("nested null", !@is_error(f_nested(0)))
  >     fails += check("ptr val", !@is_error(f_ptr(1, &x)))
  >     fails += check("arg val", take(41) == 41)
  >     fails += check("arg null", take(null) == 7)
  >     fails += check("arg err", take(E.Second) == 9)
  >     var assigned: ?i32 | E = 41
  >     fails += check("assign val", take(assigned) == 41)
  >     assigned = null
  >     fails += check("assign null", !@is_error(assigned) && assigned == null)
  >     assigned = E.Second
  >     fails += check("assign err", @is_error(assigned))
  >     const holder = Holder { v: 41 }
  >     fails += check("field val", !@is_error(holder.v))
  >     const arr: [2]Elem = [41, null]
  >     fails += check("elem val", !@is_error(arr[0]))
  >     fails += check("elem null", !@is_error(arr[1]) && arr[1] == null)
  >     fails += check("widen val", !@is_error(widen(41)))
  >     fails += check("widen err", @is_error(widen(E.Second)))
  >     const pr = prop()
  >     fails += check("prop err tag", @is_error(pr) && pr == E.Second)
  >     const eq_opt: ?str = "found"
  >     const eq_none: ?str = null
  >     fails += check("opt eq null", !(eq_opt == null) && eq_none == null)
  >     fails += check("opt eq opt", !(eq_opt == eq_none))
  >     const eq_union: ?i32 | E = 41
  >     fails += check("union eq value", eq_union == 41)
  >     const eq_err: str | E = E.Second
  >     fails += check("union eq error", eq_err == E.Second)
  >     if fails == 0 { return 42 }
  >     return fails
  > }
  > EOF
  $ ../../src/main.exe run --mode debug main.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> main.va:66:12
     |
  66 |     var x: i32 = 41
     |            ^^^
  exit=42
  $ ../../src/main.exe run --mode release-safe main.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> main.va:66:12
     |
  66 |     var x: i32 = 41
     |            ^^^
  exit=42
  $ ../../src/main.exe run --mode release-fast main.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> main.va:66:12
     |
  66 |     var x: i32 = 41
     |            ^^^
  exit=42
  $ ../../src/main.exe run --mode release-small main.va; echo exit=$?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> main.va:66:12
     |
  66 |     var x: i32 = 41
     |            ^^^
  exit=42
