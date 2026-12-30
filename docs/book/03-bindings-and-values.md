# Bindings and values

Every program is, at bottom, values with names. This chapter is about how names come into existence in VA, what you
are allowed to do with them, and where they stop existing. The types those values can have are the subject of
[Types](04-types.md), the next chapter. Here we only need a handful: `i32` (a 32-bit signed integer), `f64` (a 64-bit
float), `bool`, `char` (one Unicode scalar value), and `str` (text).

VA is strict about declarations, on purpose. In many languages `x = 42` might declare `x` or might reassign it,
depending on what came before, and a typo can silently create a new variable while the one you meant to update keeps
its old value. VA removes that ambiguity: declaring a name and assigning to a name are spelled differently, and the
declaration also says whether the value may ever change. A whole class of "why did nothing happen" bugs becomes a
compile error with a helpful message.

A note on the examples. Most programs print with `fmt.println`, which you met in the getting started chapter. Printing
can fail (the output might be closed, for instance), so `fmt.println` returns a value that can be an error. The
examples write `_ = fmt.println(...)`, which evaluates the call and explicitly discards its result, keeping the focus
on bindings rather than error handling. Real programs should usually propagate that error instead, as
[Errors and optionals](07-errors-and-optionals.md) explains. The `_ =` form itself is covered later in this chapter.

## The three declaration forms

There are exactly three ways to declare a binding:

- `const` declares a runtime value that never changes after declaration.
- `var` declares a runtime value that may be reassigned.
- `comptime const` declares a value computed at compile time, known to the compiler itself.

That is the whole list. There is no `let`, no `val`, and no bare declaration. Here is a program using all three:

```va
const fmt = @import("fmt")

fn main(): void {
    const answer = 42
    var score = 10
    comptime const max_score = 100
    score = score + answer
    _ = fmt.println("answer {} score {} max {}", [answer, score, max_score])
}
```

Output:

```text
answer 42 score 52 max 100
```

The import at the top is itself a `const` binding: `fmt` is a value (a package), bound with the same syntax as any
other constant. Inside `main`, `score = score + answer` is a reassignment, not a declaration, because `score` was
already declared with `var`. Each type was inferred from its initializer: all three bindings are `i32`, the default
integer type.

Prefer `const` whenever the value does not need to change. That is not just style. A `const` tells every reader that
this name means one thing for its whole lifetime, and it lets the compiler reject accidental writes. Reach for `var`
only when reassignment is the point, such as an accumulator or a counter.

## Annotating types

You may write the type explicitly after a colon, between the name and the `=`, as in TypeScript and Zig:

```va
const fmt = @import("fmt")

fn main(): void {
    const count: i32 = 42
    const ratio: f64 = 1.5
    const ready: bool = true
    const label: str = "va"
    _ = fmt.println("{} {} {} {}", [count, ratio, ready, label])
}
```

Output:

```text
42 1.5 true va
```

Annotations are optional when the initializer makes the type clear. Inference is local: an integer literal is `i32` and
a float literal is `f64` unless an annotation says otherwise. Write the annotation when it documents intent, or when
the default is not the type you want (a `u8` counter, say). Inference never crosses a function boundary: parameters
always carry annotations, as [Functions and control flow](05-functions-and-control-flow.md) shows.

## `const` is runtime, `comptime const` is compile time

The difference is when the value exists. A plain `const` is an ordinary runtime value that happens to be immutable:
its initializer runs when execution reaches the declaration. A `comptime const` must be computable at compile time,
from literals and other compile-time values, and the compiler knows the value itself. That makes it usable where the
compiler needs a number while it is still compiling, such as an array length:

```va
const fmt = @import("fmt")

comptime const max_items = 3
const greeting: str = "hi"

fn main(): void {
    const xs: [max_items]i32 = [40, 1, 1]
    _ = fmt.println("{} {} {}", [greeting, max_items, xs[0] + xs[1] + xs[2]])
}
```

Output:

```text
hi 3 42
```

Here `max_items` and `greeting` are declared at module scope, outside any function. Module-scope `const` and
`comptime const` declarations are visible throughout the module regardless of order, so file layout is a style choice
rather than a semantic one. The compiler also folds some plain `const` initializers early, so a plain
`const n = 3` can serve as an array length today; `comptime const` is the spelling that guarantees the value is
known at compile time and is checked that way, so use it where the compiler needs the value. A plain `const`
initialized from a runtime value cannot be an array length, and the diagnostic there asks for a literal or a
`comptime const`.

If a `comptime const` initializer reaches for a runtime value, the compiler says so. This fragment, inside a
function, is a common mistake:

```va-fragment
    var n = 40
    comptime const x = n + 2
```

```text
error[E0318]: comptime const `x` must be known at compile time, but its initializer uses a runtime value. Use literals, other comptime consts, @size_of/@align_of/@offset_of, or a plain `const` for a runtime value
```

The fix is usually to drop the `comptime`, unless you actually need the value during compilation. Module-scope `var`
also exists, for genuine global state, but accessing a mutable module global requires an `unsafe` block, because
shared mutable state is where data races come from. That story belongs to [Memory](08-memory.md); for now, keep
mutable state inside functions.

## Reassignment and compound assignment

A bare `name = expr` only ever reassigns an existing `var`. It never declares. If the name was not declared, or was
declared with `const`, the assignment is an error (both cases appear under common mistakes).

Because "update this value based on its old value" is so common, VA has compound assignment operators. `n += 5` means
`n = n + 5`, and the same pattern works for the other arithmetic and bitwise operators:

```va
const fmt = @import("fmt")

fn main(): void {
    var n = 10
    n += 5
    n -= 3
    n *= 2
    _ = fmt.println("{}", [n])
    var m = 17
    m /= 5
    m %= 3
    _ = fmt.println("{}", [m])
}
```

Output:

```text
24
0
```

Compound assignment is still assignment, so the target must be a `var` (or a field or element of a mutable value, as
later chapters show). The assigned value must have the same type as the binding. A binding's type is fixed at
declaration; `var` means the value may change, not that the type may:

```va-fragment
var x = 1
x = "two"
```

```text
error[E0300]: assignment: expected i32, found str. These are different types and VA does not convert between them automatically
```

## Statements, newlines, and comments

Statements end at newlines. There are no semicolons in VA, and writing one is an error that tells you exactly that
(see common mistakes). A statement may span several lines when it is syntactically incomplete: after a binary
operator, after a comma, or inside unclosed brackets, the line continues. You break long expressions where they read
best, with no continuation punctuation:

```va
const fmt = @import("fmt")

fn main(): void {
    const total = 1 +
        2 +
        3
    const xs: [3]i32 = [
        10,
        20,
        30,
    ]
    _ = fmt.println("{} {}", [total, xs[2]])
}
```

Output:

```text
6 30
```

Note the trailing comma after `30`. It is allowed, and it keeps diffs small when you add another element later.

Comments come in three forms. `//` runs to the end of the line. `/* ... */` block comments nest, so you can comment
out a region that already contains block comments without the first `*/` ending your comment early. `///` is a doc
comment, attached to the declaration that follows it and used by the documentation tooling:

```va
const fmt = @import("fmt")

/// Entry point for the comment tour.
fn main(): void {
    // A line comment.
    /* A block comment /* with a nested one inside */ still going. */
    const x = 42 // Trailing comments work too.
    _ = fmt.println("{}", [x])
}
```

Output:

```text
42
```

## Discarding a value with `_ =`

Sometimes you evaluate an expression for its effect and throw the result away. That is `_ = expr`: it evaluates the
expression and binds nothing. You have seen it discarding the result of `fmt.println` in every example so far.

The discard has to be explicit because silently dropping values is how errors get lost. In particular, `const _ =
expr` declares nothing, and the compiler rejects it while pointing at the right spelling:

```va-fragment
const _ = 42
```

```text
error[E0307]: `const _ = ...` does not declare anything. To discard a value, write `_ = ...`
```

The same applies to `var _ = expr` and `comptime const _ = expr`. One exception: a value that must be finished
exactly once, such as a thread join handle, cannot be discarded even with `_ =`. Discarding is for values that are
safe to ignore, and the compiler knows the difference.

## Destructuring

Tuples and other product values can be taken apart at declaration time. The declaration still needs its keyword, and
`_` in the pattern discards that part:

```va
const fmt = @import("fmt")

fn main(): void {
    const pair: [i32, i32] = [40, 2]
    const [a, b] = pair
    _ = fmt.println("{} {}", [a, b])
    const [first, _] = pair
    _ = fmt.println("{}", [first])
}
```

Output:

```text
40 2
40
```

Use `var` instead of `const` when the pieces need to change later. A bare pattern without a keyword only reassigns
existing `var` names, so it cannot introduce new ones. This fragment fails, once for each name:

```va-fragment
const pair: [i32, i32] = [40, 2]
[a, b] = pair
```

```text
error[E0307]: `a` has not been declared. Write `const a = ...` for a value that never changes, or `var a = ...` if it changes; a bare pattern only reassigns existing `var` names
```

When the names already exist as `var` bindings, the bare pattern updates several at once, including swapping:

```va
const fmt = @import("fmt")

fn main(): void {
    var x = 1
    var y = 2
    const swapped: [i32, i32] = [y, x]
    [x, y] = swapped
    _ = fmt.println("{} {}", [x, y])
}
```

Output:

```text
2 1
```

Tuples themselves, including the `.0` and `.1` accessors, are covered in [Types](04-types.md). Destructuring an enum
is different: because an enum value might be any of its variants, taking it apart requires a `switch` with
exhaustiveness checking, which belongs to [Functions and control flow](05-functions-and-control-flow.md).

## Scope and shadowing

Bindings are block scoped and there is no hoisting. A name is visible from its declaration to the end of the
enclosing block, and nowhere else. Reading a name outside its block is an error:

```va-fragment
const fmt = @import("fmt")
fn main(): void {
    if true {
        const inside = 42
        _ = fmt.println("{}", [inside])
    }
    _ = fmt.println("{}", [inside])
    return
}
```

```text
error[E0200]: `inside` is not defined here. Check the spelling, or declare it before this point
```

Declaring the same name twice in the same scope is also an error. In many languages the second declaration silently
replaces the first, which is a classic copy and paste bug: you meant to declare `buf2`, wrote `buf` again, and later
code reads the wrong buffer. VA refuses:

```va-fragment
const x = 1
const x = 2
```

```text
error[E0201]: redeclaration of `x` in the same scope
```

Shadowing in an inner scope, however, is allowed and often useful. The inner declaration is a fresh binding that
hides the outer one until its block ends, and it may have a different type or mutability. An inner declaration can
also be initialized from the outer binding it shadows, because the new binding only exists after its initializer.
That is the idiomatic way to transform a value in steps without inventing names like `x2`:

```va
const fmt = @import("fmt")

fn main(): void {
    const x = 40
    if true {
        const x = x + 2
        _ = fmt.println("inner {}", [x])
    }
    _ = fmt.println("outer {}", [x])
    var n = 1
    if true {
        var n = "inner"
        _ = fmt.println("{}", [n])
    }
    n += 1
    _ = fmt.println("{}", [n])
}
```

Output:

```text
inner 42
outer 40
inner
2
```

Shadowing is a tool for narrowing scope, not for hiding confusion, so keep the inner block small and the intent
obvious.

## Zero-initialized `var`

Every binding in VA is initialized when it is created. There is no uninitialized state and no way to read leftover
memory. A `var` with an annotation but no initializer starts at its type's zero value: `0` for numbers, `false` for
`bool`, `null` for an optional:

```va
const fmt = @import("fmt")

fn main(): void {
    var count: i32
    var ready: bool
    var ratio: f64
    _ = fmt.println("{} {} {}", [count, ready, ratio])
    count = 5
    _ = fmt.println("{}", [count])
}
```

Output:

```text
0 false 0
5
```

Only `var` may omit the initializer. A `const` without a value would be a promise with nothing behind it, and a
`comptime const` needs a compile-time value by definition:

```va-fragment
const x: i32
```

```text
error[E0120]: immutable bindings require an initializer; only `var name: T` may omit one
```

Zero-initialization is only available when the all-zero value is valid for the type. A non-nullable pointer has no
valid zero value, so it must be initialized explicitly, or declared as an optional that starts as `null` and is
assigned later. Optionals are previewed in [Types](04-types.md) and treated fully in
[Errors and optionals](07-errors-and-optionals.md).

## Common mistakes

The mistakes in this chapter are mostly spellings carried over from other languages, and VA's diagnostics teach the VA
spelling at the moment you need it. Each fragment below is shown with the diagnostic it produces. You can look up any
code with `va explain`, for example `va explain E0307`.

Assigning to a name that was never declared, expecting the assignment to declare it:

```va-fragment
x = 42
```

```text
error[E0307]: `x` has not been declared. Write `const x = ...` for a value that never changes, or `var x = ...` if it changes
```

Reaching for `let` out of habit:

```va-fragment
let x = 42
```

```text
error[E0115]: `let` is not VA syntax. Write `const x = 42` for a value that never changes, or `var x = 42` if it changes
```

Ending a statement with a semicolon:

```va-fragment
const x = 42;
```

```text
error[E0101]: semicolons are not used in VA. End each statement with a newline instead
```

Trying to reassign a `const`:

```va-fragment
const x = 1
x = 2
```

```text
error[E0307]: cannot assign to `x` because it was declared with `const`. Declare it as `var x = ...` if it needs to change
```

In each case the fix is the one the diagnostic names. That is a deliberate design goal: the common wrong spellings
are recognized and answered with the right one, rather than a generic parse failure. The syntax summary in
[Appendix A](appendix-a-syntax.md) collects all of these forms in one place.

## Summary

- Declare with `const` (immutable runtime value), `var` (mutable runtime value), or `comptime const` (compile-time
  value). There are no other forms.
- Bare assignment only reassigns an existing `var`. It never declares, and assigning to an undeclared name or a
  `const` is an error that shows the correct spelling.
- Annotations go after the name: `const count: i32 = 42`. Without one, the type is inferred from the initializer.
- Statements end at newlines, there are no semicolons, and a line continues while it is syntactically incomplete.
- Comments are `//`, nested `/* ... */`, and `///` for documentation.
- `_ = expr` discards a value explicitly. `const _ = expr` is rejected.
- Destructuring declarations need `const` or `var`, and `_` discards a part.
- Same-scope redeclaration is an error; inner-scope shadowing is allowed.
- A `var` without an initializer is zero-initialized. `const` always needs an initializer.

Next, [Types](04-types.md) looks at what values can be: numbers, text, arrays, slices, tuples, and a first taste of
optionals and pointers.

## Exercises

1. Declare a `const` temperature in Celsius, convert it to Fahrenheit in a second `const` (multiply by 9, divide by
   5, add 32, all with integers), and print both. Then make the first declaration a `var`, update it with `+=`, and
   convert again.
2. Take the shadowing example and remove the inner block so both `const x` declarations sit in the same scope. Run
   it, read the diagnostic, and fix it two ways: once by renaming, once by shadowing in a block.
3. Declare a `comptime const` for the sides on a die and use it as the length of an array of roll counts. Print the
   sum of the counts. Then try to make the length depend on a `var` instead, once through a plain `const` and once
   through a `comptime const`, and read both diagnostics.
4. Declare `var total: i32` with no initializer, add three numbers with `+=`, and print it. Then try the same with
   `const` and explain the error in your own words.
