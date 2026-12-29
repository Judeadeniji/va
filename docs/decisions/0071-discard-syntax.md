# 0071: Discard is `_ = expr`, never `const _`

**Status: Accepted (user ruling, 2026-12-29).** Amends
decisions/0069 (binding forms).

## Ruling

- `_ = expr` is the explicit discard statement, accepted wherever a
  statement is allowed. It evaluates the expression and binds nothing.
- `const _ = expr`, `var _ = expr`, and `comptime const _ = expr` are
  rejected with a plain diagnostic suggesting `_ = expr`. A declaration
  keyword in front of `_` declares nothing, so it is not a declaration.
- `_` inside a destructuring pattern keeps working:
  `const [a, _] = pair` binds `a` and discards the second element.
- Discarding an error union with `_ = expr` is allowed, because the
  discard is explicit and visible.
- Discarding a must-consume value (a join handle, a cancel source) with
  `_ = expr` is still an error. Those values must be finished exactly
  once, and no spelling of discard changes that.

```va
fn main(): i32 {
    _ = compute() // result intentionally ignored
    return 0
}
```

## Rationale

One spelling for discard keeps it greppable and unambiguous. `const _`
borrowed declaration syntax for something that declares nothing, which
read as a binding and hid the intent to throw the value away.
