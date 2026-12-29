Data-race classification (decision 0086): potential races in safe
code are compile errors naming a fix; const scalar and static str
scope captures still run.


  $ cat > slice_capture.va <<'VAEOF'
  > const thread = @import("thread")
  > fn main(): i32 {
  >     const xs: []const i32 = [40, 2]
  >     var total = 0
  >     thread.scope {
  >         const h = thread.spawn(fn(): i32 { return xs[0] })
  >         const r = h.join()
  >         total = if @is_error(r) { 1 } else { r }
  >     }
  >     return total
  > }
  > VAEOF
  $ ../../src/main.exe check slice_capture.va 2>&1 | grep -o 'E0514' | head -1
  E0514

  $ cat > var_capture.va <<'VAEOF'
  > const thread = @import("thread")
  > fn main(): i32 {
  >     var x = 42
  >     var total = 0
  >     thread.scope {
  >         const h = thread.spawn(fn(): i32 { return x })
  >         const r = h.join()
  >         total = if @is_error(r) { 1 } else { r }
  >     }
  >     return total
  > }
  > VAEOF
  $ ../../src/main.exe check var_capture.va 2>&1 | grep -o 'E0514' | head -1
  E0514

  $ cat > fn_param.va <<'VAEOF'
  > const thread = @import("thread")
  > fn run(f: fn(): i32): i32 {
  >     const h = thread.spawn(f)
  >     const r = h.join()
  >     return if @is_error(r) { 1 } else { r }
  > }
  > fn main(): i32 { return run(fn(): i32 { return 42 }) }
  > VAEOF
  $ ../../src/main.exe check fn_param.va 2>&1 | grep -o 'E0514' | head -1
  E0514

  $ cat > fn_field.va <<'VAEOF'
  > const thread = @import("thread")
  > struct S { f: fn(): i32 }
  > fn work(): i32 { return 42 }
  > fn main(): i32 {
  >     const s = S { f: work }
  >     const h = thread.spawn(s.f)
  >     const r = h.join()
  >     return if @is_error(r) { 1 } else { r }
  > }
  > VAEOF
  $ ../../src/main.exe check fn_field.va 2>&1 | grep -o 'E0514' | head -1
  E0514

  $ cat > struct_slice.va <<'VAEOF'
  > const thread = @import("thread")
  > struct S { items: []i32 }
  > fn main(): i32 {
  >     const s = S { items: [42] }
  >     var total = 0
  >     thread.scope {
  >         const h = thread.spawn(fn(): i32 { return s.items[0] })
  >         const r = h.join()
  >         total = if @is_error(r) { 1 } else { r }
  >     }
  >     return total
  > }
  > VAEOF
  $ ../../src/main.exe check struct_slice.va 2>&1 | grep -o 'E0514' | head -1
  E0514

  $ cat > erased_alloc.va <<'VAEOF'
  > const thread = @import("thread")
  > const heap = @import("heap")
  > const mem = @import("mem")
  > fn main(): i32 {
  >     var alloc: mem.Allocator = heap.page()
  >     var total = 0
  >     thread.scope {
  >         const h = thread.spawn(fn(): i32 {
  >             var a = alloc
  >             const xs = mem.alloc_slice(u8, &a, 4)
  >             return if @is_error(xs) { 1 } else { 42 }
  >         })
  >         const r = h.join()
  >         total = if @is_error(r) { 1 } else { r }
  >     }
  >     return total
  > }
  > VAEOF
  $ ../../src/main.exe check erased_alloc.va 2>&1 | grep -o 'E0514' | head -1
  E0514

  $ cat > join_slice.va <<'VAEOF'
  > const thread = @import("thread")
  > const heap = @import("heap")
  > const mem = @import("mem")
  > fn work(): []u8 {
  >     var alloc = heap.page()
  >     const xs = mem.alloc_slice(u8, &alloc, 1)
  >     if @is_error(xs) { return [] }
  >     var ys = xs
  >     ys[0] = 42
  >     return ys
  > }
  > fn main(): i32 {
  >     const h = thread.spawn(work)
  >     const r = h.join()
  >     return if @is_error(r) { 1 } else { i32(r[0]) }
  > }
  > VAEOF
  $ ../../src/main.exe check join_slice.va 2>&1 | grep -o 'E0514' | head -1
  E0514

  $ cat > global_indirect.va <<'VAEOF'
  > const thread = @import("thread")
  > var g: i32 = 42
  > fn read_g(): i32 { return g }
  > fn main(): i32 {
  >     const h = thread.spawn(read_g)
  >     const r = h.join()
  >     return if @is_error(r) { 1 } else { r }
  > }
  > VAEOF
  $ ../../src/main.exe check global_indirect.va 2>&1 | grep -o 'E0400' | head -1
  E0400

  $ cat > ok.va <<'VAEOF'
  > const thread = @import("thread")
  > const label: str = "answer"
  > fn main(): i32 {
  >     const base = 40
  >     var total = 0
  >     thread.scope {
  >         const h = thread.spawn(fn(): i32 { return base + 2 })
  >         const r = h.join()
  >         total = if @is_error(r) { 1 } else { r }
  >     }
  >     if label != "answer" { return 2 }
  >     return total
  > }
  > VAEOF
  $ timeout 10 ../../src/main.exe run --mode debug ok.va; echo $?
  42
  $ timeout 10 ../../src/main.exe run --mode release-safe ok.va; echo $?
  42
  $ timeout 10 ../../src/main.exe run --mode release-fast ok.va; echo $?
  42
  $ timeout 10 ../../src/main.exe run --mode release-small ok.va; echo $?
  42
