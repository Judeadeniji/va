# Memory

VA has explicit memory and no garbage collector, no hidden allocator, and no
background runtime. If code allocates, you can see where the memory comes
from.

## Frames and values

Local values live in the function's frame. Slices and strings are views:
a pointer plus a length. A slice of frame memory must not escape the frame,
and the compiler checks that. Returning a slice of a local array is rejected
with a plain diagnostic instead of dangling.

## Allocators

Dynamic allocation takes an explicit allocator. A function or closure that
allocates is marked `fn[alloc]`, so allocation is visible in the type:

```va
fn main(): i32 {
  const f = fn[alloc](x: i32): i32 { return x + 2 }
  return f(40)
}
```

A plain `fn` may capture locals. `fn[alloc]` is required when a closure
escapes its frame. There is no global default allocator to fall back on.

Status note: the allocator-backed collections and heap packages are part of
the standard library, which is not yet written. The type-level rules above
are enforced today; the library surface arrives with the stdlib.

## Unsafe

Safe VA code has zero undefined behavior. Operations that can break that,
raw pointer dereference, `extern` calls, unchecked conversions, live behind
`unsafe`:

```va
fn main(): i32 {
  var x = 42
  const p = &x
  unsafe {
    return *p
  }
}
```

Keep `unsafe` blocks small and say why the operation is sound in a comment.
Checked arithmetic is the default: overflow panics in checked modes rather
than wrapping silently. Bounds checks panic rather than reading past a
slice.
