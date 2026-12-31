Regression: `.len` on a fixed array emitted a slice-length extract
from the array value, so codegen took element 1 as the length and
LLVM rejected the module (`%v5` defined with type `double` but
expected `i64`). A fixed array is not a fat pointer; its length is
the static size. This is the exact minimal repro, pinned by name.

  $ cat > array_len_repro.va <<'EOF'
  > pub fn main(): i32 {
  >     const a: [3]f64 = [1.0, 2.0, 3.0]
  >     if a.len == 3 { return 42 }
  >     return 7
  > }
  > EOF
  $ ../../src/main.exe run array_len_repro.va; echo "exit=$?"
  exit=42

Variants: f32 and i32 element arrays, nested arrays, a call result
as the base, slice and str lengths (still fat pointers), and a
for loop over a non-addressable array value, which took the same
slice-length path for its limit.

  $ cat > array_len_variants.va <<'EOF'
  > fn make(): [3]f64 { return [1.0, 2.0, 3.0] }
  > pub fn main(): i32 {
  >     const a32: [3]f32 = [1.0, 2.0, 3.0]
  >     if a32.len != 3 { return 1 }
  >     const ai: [3]i32 = [10, 20, 30]
  >     if ai.len != 3 { return 2 }
  >     const nested: [2][3]f64 = [[1.0, 2.0, 3.0], [4.0, 5.0, 6.0]]
  >     if nested.len != 2 { return 3 }
  >     if nested[0].len != 3 { return 4 }
  >     if make().len != 3 { return 5 }
  >     const a: [3]f64 = [1.0, 2.0, 3.0]
  >     const s = a[0..2]
  >     if s.len != 2 { return 6 }
  >     const text = "hello"
  >     if text.len != 5 { return 7 }
  >     var count: usize = 0
  >     for x in make() {
  >         if x > 0.0 { count = count + 1 }
  >     }
  >     if count != 3 { return 8 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run array_len_variants.va; echo "exit=$?"
  exit=42
