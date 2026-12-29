# Agent guide

Dense rules for coding agents writing VA. If you remember nothing else,
remember the table.

## Do and do not

| Do | Do not |
| --- | --- |
| `const x = 42` immutable | `x = 42` to declare (reassignment only) |
| `var x = 42` mutable | `let x = 42` (no `let`) |
| `comptime const N = 42` compile-time | plain `const` where comptime is required |
| `_ = f()` discard | `const _ = f()` (rejected) |
| explicit `return expr` in functions | last expression as implicit return |
| `return` or `return void` in `void \| E` | returning an error union by accident |
| `fmt.println("hi {}", [42])?` | `try`/`catch`, `.unwrap()`, exceptions |
| `enum(error) E { Bad }` | `error enum`, `!T` spelling |
| `?T`, `null`, `v \|\| fallback` | nullable pointers, `nil`, `NULL` |
| `const fmt = @import("fmt")` | `import fmt`, `std.fmt` |
| `va dump --llvm prog.va` | `--emit-llvm-ir` (removed) |
| newline-terminated statements | semicolons |
| `#[attr]` attributes, `@intrinsic` | `@attr` |
| handle or `?` every error union | silently dropping errors |
| join or detach every `JoinHandle` | `_ = thread.spawn(...)` |
| explicit allocator, `fn[alloc]` | assuming a global allocator |
| `unsafe { ... }` for raw pointers | dereferencing outside `unsafe` |

## Canonical program

```va
const fmt = @import("fmt")

fn main(): void | io.IoError {
  fmt.println("hello {}", [42])?
  return
}
```

## Facts agents get wrong

- Function return type uses a colon: `fn add(a: i32, b: i32): i32`.
- `if` and `switch` arms yield their last expression; functions do not.
- Switch arms: `case Color.Red { 1 }`, payloads `case Shape.Circle => |r| { ... }`
  (fragment). Exhaustive, no fallthrough.
- Methods are free functions with `self` first: `fn sum(self: *Point): i32`,
  called as `p.sum()`. No `impl` blocks, no classes.
- Struct fields are private unless `pub` per field.
- Generics are type functions: `fn max(T: type, a: T, b: T): T`, and
  `fn List(T: type): type` returning `struct { ... }`. No `comptime` keyword
  on a type parameter, no angle brackets. Templates are same-module only
  for now.
- General unions narrow: `case i32 { ... }`, `case str => |s| { ... }`,
  `if x is i32 { ... }`. Exhaustiveness is checked.
- No implicit numeric conversion.
- Binary name defaults to the entry stem: `prog.va` builds `prog`.
- Exit codes: 0 ok, 1 compile/test failure, 2 usage, 101 panic.
- `va` alone prints grouped help. `va help <cmd>` for subcommand help.
- Printing works today. Full stdlib packages do not exist yet; do not invent
  `collections`, `fs`, or `math` APIs. Check with `va check` and read the
  diagnostic; it will tell you the fix in plain language.
