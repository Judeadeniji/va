Type comparison: `T == U`, `T != U`, and `@type_eq(A, B)` compare
types at compile time. Identity is nominal and canonical: aliases
expand, re-exports name the original declaration, and distinct
structs with identical fields are different types.

  $ cat > identity.va <<'EOF'
  > struct P { x: i32 }
  > struct Q { x: i32 }
  > type UserId = i32
  > fn main(): i32 {
  >     var total = 0
  >     if P == P { total += 1 }
  >     if P != Q { total += 2 }
  >     if UserId == i32 { total += 4 }
  >     if @type_eq(?i32, ?i32) { total += 8 }
  >     if !@type_eq(*i32, *str) { total += 16 }
  >     if !@type_eq([]u8, []const u8) { total += 32 }
  >     return total - 21
  > }
  > EOF
  $ ../../src/main.exe run identity.va; echo "exit=$?"
  exit=42

A type comparison in an `if` prunes the untaken branch: it is parsed
but not typechecked, so each branch may use operations that only make
sense for its type. The same holds for `comptime if` with any
compile-time-known condition.

  $ cat > prune.va <<'EOF'
  > fn describe(T: type, x: T): i32 {
  >     if T == i32 {
  >         return x + 1
  >     } else if T == str {
  >         return i32(x.len)
  >     } else {
  >         return 0
  >     }
  > }
  > fn sized(T: type, x: T): i32 {
  >     comptime if @size_of(T) == 4 {
  >         return x + 1
  >     } else {
  >         return 0
  >     }
  > }
  > fn main(): i32 {
  >     return describe(i32, 35) + describe(str, "hello") + sized(i32, 0)
  > }
  > EOF
  $ ../../src/main.exe run prune.va; echo "exit=$?"
  exit=42

An early return in the taken branch does not make the fallback after
the conditional unreachable: other instantiations take the other side.

  $ cat > fallback.va <<'EOF'
  > fn f(T: type): i32 {
  >     if T == i32 { return 2 }
  >     return 0
  > }
  > fn main(): i32 { return f(i32) + f(str) + 40 }
  > EOF
  $ ../../src/main.exe run fallback.va; echo "exit=$?"
  exit=42

`switch` over a type selects one arm at compile time. Only the
selected arm body is typechecked. An `else` arm is required, because
the set of types is open-ended.

  $ cat > switch_type.va <<'EOF'
  > struct Point { x: i32 }
  > fn code(T: type, x: T): i32 {
  >     switch T {
  >         case i32 { return x + 1 }
  >         case Point { return x.x }
  >         case []u8 { return i32(x.len) }
  >         else { return 0 }
  >     }
  > }
  > fn main(): i32 {
  >     const p = Point { x: 4 }
  >     const bytes: []u8 = [1, 2, 3]
  >     return code(i32, 34) + code(Point, p) + code([]u8, bytes) + code(bool, true)
  > }
  > EOF
  $ ../../src/main.exe run switch_type.va; echo "exit=$?"
  exit=42

Composite and generic types compare on either side, and a type
function can choose its returned type by comparing its parameter.

  $ cat > composite.va <<'EOF'
  > const collections = @import("collections")
  > fn f(T: type): i32 {
  >     if T == collections.List(i32) { return 1 }
  >     if T == []u8 { return 2 }
  >     if T == ?i32 { return 4 }
  >     if T == *i32 { return 8 }
  >     if *str == T { return 16 }
  >     if T == vec(i32, 4) { return 32 }
  >     return 0
  > }
  > fn Pick(T: type): type {
  >     if T == i32 { return str }
  >     return bool
  > }
  > fn main(): i32 {
  >     const picked: Pick(i32) = "hi"
  >     if picked != "hi" { return 1 }
  >     return f(collections.List(i32)) + f([]u8) + f(?i32) + f(*i32) +
  >         f(*str) + f(vec(i32, 4)) + f([]const u8) + f([2]i32) - 21
  > }
  > EOF
  $ ../../src/main.exe run composite.va; echo "exit=$?"
  exit=42

Type comparisons are compile-time constants, usable in
`comptime const` at file scope and inside generic functions.

  $ cat > comptime_const.va <<'EOF'
  > comptime const same: bool = @type_eq(i32, i32)
  > comptime const diff: bool = i32 != str
  > fn g(T: type): i32 {
  >     comptime const is_int: bool = T == i32
  >     if is_int { return 2 }
  >     return 0
  > }
  > fn main(): i32 {
  >     if same && diff { return g(i32) + g(str) + 40 }
  >     return 1
  > }
  > EOF
  $ ../../src/main.exe run comptime_const.va; echo "exit=$?"
  exit=42

Misuse is a plain diagnostic, never a silent answer.

  $ cat > type_vs_value.va <<'EOF'
  > fn f(T: type): bool { return T == 42 }
  > fn main(): i32 { if f(i32) { return 42 } return 0 }
  > EOF
  $ ../../src/main.exe check type_vs_value.va; echo "exit=$?"
  error[E0305]: this compares a type with a value of type i32. Compare two types, for example `T == i32`, or test a union value with `x is i32` (in instantiation `f(i32)`)
    --> type_vs_value.va:1:30
    |
  1 | fn f(T: type): bool { return T == 42 }
    |                              ^^^^^^^
    --> type_vs_value.va:2:21
    = note: instantiated here
  exit=1
  $ cat > value_vs_type.va <<'EOF'
  > fn main(): i32 {
  >     const x = 1
  >     if x == i32 { return 42 }
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check value_vs_type.va; echo "exit=$?"
  error[E0305]: this compares a value of type i32 with a type. Compare two types, for example `T == i32`, or test a union value with `x is i32`
    --> value_vs_type.va:3:8
    |
  3 |     if x == i32 { return 42 }
    |        ^^^^^^^^
  exit=1
  $ cat > order.va <<'EOF'
  > fn f(T: type): bool { return T < i32 }
  > fn main(): i32 { if f(i32) { return 42 } return 0 }
  > EOF
  $ ../../src/main.exe check order.va; echo "exit=$?"
  error[E0305]: types have no order, so `i32` cannot be compared with `i32` this way. Use `==` or `!=` to compare types (in instantiation `f(i32)`)
    --> order.va:1:30
    |
  1 | fn f(T: type): bool { return T < i32 }
    |                              ^^^^^^^
    --> order.va:2:21
    = note: instantiated here
  exit=1
  $ cat > switch_dup.va <<'EOF'
  > fn f(T: type): i32 {
  >     switch T {
  >         case i32 { return 1 }
  >         case i32 { return 2 }
  >         else { return 0 }
  >     }
  > }
  > fn main(): i32 { return f(i32) }
  > EOF
  $ ../../src/main.exe check switch_dup.va; echo "exit=$?"
  error[E0316]: duplicate switch arm for type `i32` (in instantiation `f(i32)`)
    --> switch_dup.va:4:9
    |
  4 |         case i32 { return 2 }
    |         ^^^^^^^^^^^^^^^^^^^^^
    --> switch_dup.va:8:25
    = note: instantiated here
  exit=1
  $ cat > switch_no_else.va <<'EOF'
  > fn f(T: type): i32 {
  >     switch T {
  >         case i32 { return 1 }
  >     }
  > }
  > fn main(): i32 { return f(i32) }
  > EOF
  $ ../../src/main.exe check switch_no_else.va; echo "exit=$?"
  error[E0316]: this switch over a type needs an `else` arm, because there are always types it does not name (in instantiation `f(i32)`)
    --> switch_no_else.va:2:5
    |
  2 |     switch T {
    |     ^^^^^^^^^^
    --> switch_no_else.va:6:25
    = note: instantiated here
  exit=1

Literal arithmetic still widens to the expected type; comparison
operands do not inherit the boolean expected type.

  $ cat > widen.va <<'EOF'
  > fn take(x: i64): i64 { return x }
  > fn main(): i32 {
  >     const wide: i64 = 1 + 2
  >     if wide != 3 { return 1 }
  >     return i32(take(2 - 2 + 1)) + 41
  > }
  > EOF
  $ ../../src/main.exe run widen.va; echo "exit=$?"
  exit=42

`@type_eq(value, T)` reflects on a value: whether its type is `T`.
The value is typechecked but not evaluated, and the branch prunes
like a type comparison, so generic code can branch on the type of
its argument without naming the type parameter.

  $ cat > reflect.va <<'EOF'
  > struct Point { x: i32 }
  > fn describe(T: type, x: T): i32 {
  >     if @type_eq(x, i32) {
  >         return x + 1
  >     } else if @type_eq(x, str) {
  >         return i32(x.len)
  >     } else {
  >         return 0
  >     }
  > }
  > fn boom(): i32 { return 1 / 0 }
  > comptime const lit_int: bool = @type_eq(42, i32)
  > fn main(): i32 {
  >     const p = Point { x: 4 }
  >     var total = describe(i32, 35) + describe(str, "hello")
  >     if @type_eq(p, Point) { total += 1 }
  >     if @type_eq(p.x, i32) { total += 1 }
  >     if @type_eq(boom(), i32) { total += 1 }
  >     if !@type_eq(42, i64) { total += 1 }
  >     if lit_int { total -= 3 }
  >     return total
  > }
  > EOF
  $ ../../src/main.exe run reflect.va; echo "exit=$?"
  exit=42
  $ cat > reflect_bad.va <<'EOF'
  > fn main(): i32 {
  >     const x = 1
  >     if @type_eq(x, 42) { return 42 }
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check reflect_bad.va; echo "exit=$?"
  error[E0318]: @type_eq second argument is a type, for example @type_eq(value, i32) or @type_eq(T, i32)
    --> reflect_bad.va:3:20
    |
  3 |     if @type_eq(x, 42) { return 42 }
    |                    ^^
  exit=1
