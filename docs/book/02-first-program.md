# A first real program

Chapter 1 printed one line. This chapter builds a small program that does
something: it takes a list of exam scores, turns each score into a letter grade,
rejects scores that cannot be real, computes an average, and tests itself. That
is a modest program, but it touches most of the language: bindings, functions,
conditionals, loops, arrays, errors, and tests.

We will grow it in stages, each a complete program adding one idea. This
chapter introduces those ideas briefly, without the full rules; later chapters
formalize them (bindings in chapter 3, types in 4, functions in 5, enums in 6,
errors in 7). "For now" means the full story is coming.

## Stage 1: one score, one grade

Start with the smallest useful piece: a function that maps a numeric score to a
letter, and a `main` that prints the result. Save this complete program as
`main.va`:

```va
const fmt = @import("fmt")
const io = @import("io")
fn letter(score: i32): str {
    if score >= 90 {
        return "A"
    } else if score >= 80 {
        return "B"
    } else if score >= 70 {
        return "C"
    } else if score >= 60 {
        return "D"
    } else {
        return "F"
    }
}
fn main(): void | io.IoError {
    const name = "Ada"
    const score = 92
    fmt.println("{name} scored {}", [score])?
    fmt.println("grade: {}", [letter(score)])?
    return
}
```

Run it with `va run main.va`:

```text
Ada scored 92
grade: A
```

`fn letter(score: i32): str` declares a function. The parameter is named `score`
and typed `i32`, a 32 bit signed integer. The return type after the colon is
`str`, VA's string type. Types are written after the name they describe,
separated by a colon, for parameters, return values, and bindings alike. Chapter
4 covers the type system; for now, `i32` and `str` are enough.

Inside `letter`, an `if` / `else if` / `else` chain picks the grade.
Conditions need no parentheses. Every branch ends in an explicit `return`,
because VA never returns a value implicitly, and the compiler checks that every
path returns a `str`. The final `else` is not decoration: without it a low
score would fall off the end, which is a compile error (see common mistakes).

In `main`, `const name = "Ada"` and `const score = 92` bind values that never
change. The types are inferred from the values: `name` is a `str` and `score` is
an integer. You can write the type explicitly when you want to, as in this
fragment:

```va-fragment
    const score: i32 = 92
```

That fragment is the same binding with its type spelled out. Inference is the
common case; explicit types earn their place when the value alone does not say
enough, as stage 2 shows.

Printing uses two styles, deliberately. `"{name} scored {}"` mixes
interpolation with a placeholder: `{name}` inserts the binding `name`
directly, while `{}` takes the next value from the argument array. The second
line uses a placeholder for a computed expression, `letter(score)`. Rule of
thumb: interpolate simple names, use placeholders for expressions. Format
strings are checked at compile time, so a placeholder with no argument is an
error before the program runs.

As in chapter 1, each `fmt.println` ends with `?`, propagating any I/O error out
of `main`, whose return type `void | io.IoError` declares that possibility.

## Stage 2: many scores, a loop, and an average

One score is a demo. A list of scores is a program. This stage adds an array, a
`for` loop, a mutable accumulator, and a function that averages a slice. It is a
complete program:

```va
const fmt = @import("fmt")
const io = @import("io")
fn letter(score: i32): str {
    if score >= 90 {
        return "A"
    } else if score >= 80 {
        return "B"
    } else if score >= 70 {
        return "C"
    } else if score >= 60 {
        return "D"
    } else {
        return "F"
    }
}
fn divide(total: i32, count: i32): i32 {
    return total / count
}
fn average(scores: []i32): i32 {
    var total: i32 = 0
    var count: i32 = 0
    for score in scores {
        total = total + score
        count = count + 1
    }
    return divide(count: count, total: total)
}
fn main(): void | io.IoError {
    const scores = [92, 85, 70, 60]
    for score in scores {
        fmt.println("{}: {}", [score, letter(score)])?
    }
    const mean = average(scores)
    const verdict = if mean >= 60 { "pass" } else { "fail" }
    fmt.println("average: {} ({verdict})", [mean])?
    return
}
```

```text
92: A
85: B
70: C
60: D
average: 76 (pass)
```

The array literal `[92, 85, 70, 60]` is a fixed size collection of integers,
bound with `const` because the binding never changes. The `for score in scores`
loop visits each element in order, binding it to `score` for one iteration.
There is no index to manage and no length to get wrong; when you need the
elements, this is the loop to write. Chapter 5 covers the other loop forms.

`average` takes a parameter of type `[]i32`, a slice of integers: a view over a
sequence of `i32` values, without owning them. The array from `main` passes to
it directly. Slices are how functions accept sequences of any length, and
chapter 4 and chapter 8 explain what a slice is and who owns the memory behind
it.

Inside `average`, `total` and `count` are declared with `var`, because they
change on every iteration. That is the whole difference between `const` and
`var`, and the compiler enforces it: assign to a `const` and you get an error,
shown in the common mistakes section. Their types are written explicitly, `var
total: i32 = 0`, even though inference would also pick `i32` for a bare `0`:
the annotation says at the declaration which integer type the accumulator
has, matching the `i32` scores being added. Annotate when the type matters
to a reader, not only when inference needs help.

The last line of `average` calls `divide` with named arguments, deliberately
in the opposite order from the parameter list: `divide(count: count, total:
total)`. It works because each argument names the parameter it fills. Named
arguments earn their keep when two parameters share a type and swapping them
would compile but mean something else, as with `total` and `count`. VA has no
default argument values: every parameter is supplied at every call.

Finally, `verdict` is bound to an `if` expression: `if` can produce a value,
not only choose what to do. Both branches must produce the same type, and the
`else` is required, because a value must result on every path. The average is
integer division: `307 / 4` is `76`, remainder discarded. Fractions need a
floating point type (chapter 4).

## Stage 3: scores that cannot be real

So far the program trusts its input. A score of `140` would happily grade as an
`A`, and a score of `-5` as an `F`. Real programs reject impossible input, and
in VA rejection is an error value, declared in the signature. This stage adds an
error type and makes `letter` fallible. It is a complete program:

```va
const fmt = @import("fmt")
const io = @import("io")
enum(error) GradeError {
    OutOfRange,
}
fn letter(score: i32): str | GradeError {
    if score < 0 || score > 100 {
        return GradeError.OutOfRange
    }
    if score >= 90 {
        return "A"
    } else if score >= 80 {
        return "B"
    } else if score >= 70 {
        return "C"
    } else if score >= 60 {
        return "D"
    } else {
        return "F"
    }
}
fn report(score: i32): void | GradeError | io.IoError {
    const grade = letter(score)?
    fmt.println("{}: {}", [score, grade])?
    return
}
fn main(): void | io.IoError {
    const scores = [92, 140, 60]
    for score in scores {
        const result = report(score)
        if @is_error(result) {
            fmt.eprintln("{} is not a valid score", [score])?
        }
    }
    return
}
```

```text
92: A
140 is not a valid score
60: D
```

The new declaration, `enum(error) GradeError`, defines an error type with one
variant, `OutOfRange`. An error type is an enum marked with `(error)`, and its
variants are the distinct ways an operation can fail. Chapter 6 covers enums
generally and chapter 7 covers error design; here, one variant is enough because
there is one way for a score to be invalid.

`letter` now returns `str | GradeError`: either a grade, or the error. The first
check returns the error value, `GradeError.OutOfRange`, with an ordinary
`return`. Failing is not a special control flow mechanism. It is returning a
different value, and the type says it can happen. The condition uses `||` for
logical or; VA spells the boolean operators `&&`, `||`, and `!`, not as words.

`report` shows propagation. Its return type is `void | GradeError | io.IoError`,
because it can fail in two ways: the score can be invalid, or printing can fail.
Inside, `letter(score)?` either binds the grade to `grade` and continues, or
returns the `GradeError` from `report` immediately. The `fmt.println(...)?` does
the same for the I/O error. Two different error types flow through the same
operator, and the signature lists both. Nothing is hidden: a reader of the
signature knows every way `report` can fail.

`main` takes the other approach: handling instead of propagating. It binds the
outcome of `report` to `result` and asks `@is_error(result)`, a compiler
intrinsic that tests an error union without extracting the value. On a bad
score it prints with `fmt.eprintln` (standard error) and the loop continues:
one bad score does not kill the program. Propagate with `?` or handle on the
spot is the central decision of VA error handling (chapter 7).

Note the split: grades go to standard output, complaints to standard error. A
terminal interleaves them in the order shown, because standard output is
line-buffered there. A script can separate results from complaints by
redirecting the streams apart. If both are redirected to the same file or
pipe, the complaint can appear first: standard output is block-buffered when
it is not a terminal and is flushed on exit, while standard error is never
buffered (chapter 1). Nothing is lost; only the interleaving changes.

## Stage 4: tests, and the finished program

The last stage adds tests and puts the average back, producing the finished
program. Test blocks live in the same file as the code they test, introduced by
the `test` keyword and a name. This is the complete finished program:

```va
const fmt = @import("fmt")
const io = @import("io")
enum(error) GradeError {
    OutOfRange,
}
fn letter(score: i32): str | GradeError {
    if score < 0 || score > 100 {
        return GradeError.OutOfRange
    }
    if score >= 90 {
        return "A"
    } else if score >= 80 {
        return "B"
    } else if score >= 70 {
        return "C"
    } else if score >= 60 {
        return "D"
    } else {
        return "F"
    }
}
fn divide(total: i32, count: i32): i32 {
    return total / count
}
fn average(scores: []i32): i32 {
    var total: i32 = 0
    var count: i32 = 0
    for score in scores {
        total = total + score
        count = count + 1
    }
    return divide(count: count, total: total)
}
fn report(score: i32): void | GradeError | io.IoError {
    const grade = letter(score)?
    fmt.println("{}: {}", [score, grade])?
    return
}
fn main(): void | io.IoError {
    const scores = [92, 140, 60]
    for score in scores {
        const result = report(score)
        if @is_error(result) {
            fmt.eprintln("{} is not a valid score", [score])?
        }
    }
    const valid = [92, 60]
    const mean = average(valid)
    const verdict = if mean >= 60 { "pass" } else { "fail" }
    fmt.println("average: {} ({verdict})", [mean])?
    return
}
test "letter accepts 92" {
    assert(!@is_error(letter(92)), "92 should be accepted")
}
test "letter rejects 140" {
    if !@is_error(letter(140)) {
        panic("140 should be rejected")
    }
}
test "average of 92 and 60 is 76" {
    assert(average([92, 60]) == 76, "average should be 76")
}
```

Running it gives:

```text
92: A
140 is not a valid score
60: D
average: 76 (pass)
```

The tests do not run as part of the program. They run when you ask:

```sh
va test main.va
```

```text
ok letter accepts 92
ok letter rejects 140
ok average of 92 and 60 is 76
3 passed, 0 failed
```

Inside a test, `assert` fails the test with the given message if its condition
is false. The second test shows the manual form: `panic` with an explanation.
In a running program a panic exits with code `101` (chapter 1); in a test it
simply fails that test, and the remaining tests still run.

The tests cover the happy path, the error path, and the arithmetic. Note also
that the average uses a separate `valid` array rather than filtering `scores`:
filtering needs a growable collection. The standard library has one,
`collections.List(T)`, but it needs an allocator or a caller-provided buffer
and several ideas this chapter has not introduced yet. Writing the valid
scores out is the honest small program solution for now; chapter 8 covers explicit memory and
chapter 11 the collections built on it.

## Common mistakes

### Assigning to a `const`

This complete program is wrong on purpose:

```va
fn main(): i32 {
    const x = 1
    x = 2
    return x
}
```

Saved as `main.va`, it produces:

```text
error[E0307]: cannot assign to `x` because it was declared with `const`. Declare it as `var x = ...` if it needs to change
  --> main.va:3:5
  |
3 |     x = 2
  |     ^^^^^
```

The fix is in the message: if the value changes, declare it with `var`. Prefer
`const` until the compiler tells you otherwise, so the few `var` bindings stand
out as the places state actually moves.

### Forgetting the `return`

If you come from Rust, you will write a function whose last expression is the
result. This complete program is wrong on purpose:

```va
fn double(n: i32): i32 {
    n * 2
}
fn main(): i32 {
    return double(21) - 42
}
```

The compiler answers:

```text
error[E0314]: `double` can finish without returning a value of type i32. Add `return ...` on every path that reaches the end. The last expression is not returned automatically; write `return` in front of it if that is the value you meant.
  --> main.va:1:4
  |
1 | fn double(n: i32): i32 {
  |    ^^^^^^
```

Write `return n * 2`: every value leaves through a visible `return`.

## Summary

You built a grade calculator in four stages. Functions declare typed parameters
and an explicit return type, and every path returns explicitly. `const` binds
values that never change and `var` binds values that do, with types inferred or
written after a colon. `if` is both a statement and an expression. `for`
iterates over arrays and slices, and a slice parameter lets a function accept a
sequence of any length. Named arguments make same typed parameters unambiguous,
and there are no default argument values. Errors are enum values returned in an
error union, propagated with `?`, or handled where they occur with `@is_error`.
`fmt.println` writes to standard output with `{}` placeholders and `{name}`
interpolation, and `fmt.eprintln` writes to standard error. Test blocks live
beside the code, run with `va test`, and fail through `assert` or `panic`. The
next chapters take each of these ideas in turn and give you the full rules.

## Exercises

1. Change the grade boundaries so that `85` and above is an `A`, and add a test
   that would have failed before your change. Hint: the test for `92` still
   passes either way, so pick a score between the old and new boundaries.
2. Add a fourth score, `-5`, to the finished program's `scores` array. Predict
   the full output, including which lines go to standard error, then run it and
   check. Hint: `letter` rejects both ends of the range, not only the top.
3. Write a `highest` function that takes a slice of scores and returns the
   largest one, using a `var` accumulator and a `for` loop, and print its result
   from `main`. Add a test for it. Hint: start the accumulator at `0`, and
   update it inside an `if` when the current score beats it.
4. The average discards its remainder. Change `divide` to return the remainder
   as well by writing a second function, `remainder`, and print both. Hint: VA's
   remainder operator is `%`, and `total % count` is what integer division
   throws away.
5. Make `report` print a warning to standard error as well when the grade is
   an `F`, leaving other grades as they are. Add a valid failing score such
   as `50` to `scores` to see it. Hint: compare the grade string with `==`
   for the warning, and keep the warning on standard error so the grades on
   standard output stay clean.
