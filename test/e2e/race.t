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
  >             const xs = mem.alloc_slice(u8, a, 4)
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
  >     const xs = mem.alloc_slice(u8, alloc, 1)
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
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> ok.va:2:14
    |
  2 | const label: str = "answer"
    |              ^^^
  42
  $ timeout 10 ../../src/main.exe run --mode release-safe ok.va; echo $?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> ok.va:2:14
    |
  2 | const label: str = "answer"
    |              ^^^
  42
  $ timeout 10 ../../src/main.exe run --mode release-fast ok.va; echo $?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> ok.va:2:14
    |
  2 | const label: str = "answer"
    |              ^^^
  42
  $ timeout 10 ../../src/main.exe run --mode release-small ok.va; echo $?
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
    --> ok.va:2:14
    |
  2 | const label: str = "answer"
    |              ^^^
  42

A GPA thread-safe view shares the one lock and free lists, so a
view captured by a scope child allocates safely beside the parent
while the parent keeps the owner and its deinit obligation.

  $ cat > gpa_copy_scope.va <<'VAEOF'
  > const mem = @import("mem")
  > const heap = @import("heap")
  > const thread = @import("thread")
  > fn main(): i32 {
  >     var state = heap.gpa()
  >     defer unsafe { _ = state.deinit() }
  >     var alloc = state.allocator()
  >     var first = mem.alloc_slice(u8, alloc, 16)
  >     if @is_error(first) { return 1 }
  >     const copy = state.thread_safe_allocator()
  >     var total = 0
  >     thread.scope {
  >         const h = thread.spawn(fn(): i32 {
  >             var child_state = copy
  >             var child_alloc = child_state.allocator()
  >             var i: i32 = 0
  >             var sum: i32 = 0
  >             while i < 1000 {
  >                 var block = mem.alloc_slice(u8, child_alloc, 16)
  >                 if @is_error(block) { return 1 }
  >                 var owned = block
  >                 owned[0] = 1
  >                 sum = sum + i32(owned[0])
  >                 unsafe { mem.free_slice(u8, child_alloc, owned) }
  >                 i = i + 1
  >             }
  >             return sum
  >         })
  >         const r = h.join()
  >         total = if @is_error(r) { 1 } else { r }
  >     }
  >     var a = mem.alloc_slice(u8, alloc, 16)
  >     if @is_error(a) { return 2 }
  >     var a_owned = a
  >     a_owned[0] = 7
  >     if a_owned[0] != 7 { return 3 }
  >     unsafe { mem.free_slice(u8, alloc, a_owned) }
  >     unsafe { mem.free_slice(u8, alloc, first) }
  >     if state.stats().live_allocations != 0 { return 4 }
  >     if total != 1000 { return 5 }
  >     return 42
  > }
  > VAEOF
  $ timeout 60 ../../src/main.exe run gpa_copy_scope.va; echo $?
  warning[W0022]: `alloc` is declared with `var` but never changed; use `const` so readers know it stays put
    --> gpa_copy_scope.va:7:9
    |
  7 |     var alloc = state.allocator()
    |         ^^^^^
  warning[W0022]: `first` is declared with `var` but never changed; use `const` so readers know it stays put
    --> gpa_copy_scope.va:8:9
    |
  8 |     var first = mem.alloc_slice(u8, alloc, 16)
    |         ^^^^^
  warning[W0022]: `child_alloc` is declared with `var` but never changed; use `const` so readers know it stays put
     --> gpa_copy_scope.va:15:17
     |
  15 |             var child_alloc = child_state.allocator()
     |                 ^^^^^^^^^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> gpa_copy_scope.va:16:20
     |
  16 |             var i: i32 = 0
     |                    ^^^
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> gpa_copy_scope.va:17:22
     |
  17 |             var sum: i32 = 0
     |                      ^^^
  warning[W0022]: `block` is declared with `var` but never changed; use `const` so readers know it stays put
     --> gpa_copy_scope.va:19:21
     |
  19 |                 var block = mem.alloc_slice(u8, child_alloc, 16)
     |                     ^^^^^
  warning[W0022]: `a` is declared with `var` but never changed; use `const` so readers know it stays put
     --> gpa_copy_scope.va:32:9
     |
  32 |     var a = mem.alloc_slice(u8, alloc, 16)
     |         ^
  42
