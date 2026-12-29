Performance audit regressions: range endpoints adapt literal types,
large zero aggregates lower through memset instead of crashing llc,
and sequential spawn/join does not race child teardown.

  $ cat > range_len.va <<'EOF'
  > const fmt = @import("fmt")
  > const heap = @import("heap")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var state = heap.gpa()
  >     var alloc = state.gpa_allocator()
  >     var xs: collections.List(i64) = collections.list_init(i64, alloc)
  >     for i in 0..1000 { xs.push(i64(i))? }
  >     var total: i64 = 0
  >     const view = xs.view()
  >     for i in 0..view.len { total += view[i] }
  >     fmt.println("{} {}", [xs.len, total])?
  >     xs.deinit()
  >     return
  > }
  > EOF
  $ ../../src/main.exe run range_len.va
  1000 499500
  $ ../../src/main.exe run --release-fast range_len.va
  1000 499500

  $ cat > big_fixed.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const heap = @import("heap")
  > fn main(): void | error {
  >     var storage: [1048576]u8
  >     var fixed = heap.fixed(storage[0..1048576])
  >     var alloc = fixed.allocator()
  >     var total: i64 = 0
  >     for i in 0..10000 {
  >         var xs = mem.alloc_slice(i64, &alloc, 64)?
  >         xs[0] = i64(i)
  >         xs[63] = 1
  >         total += xs[0] + xs[63]
  >         if i % 1000 == 999 { fixed.reset() }
  >     }
  >     fmt.println("{}", [total])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run big_fixed.va
  50005000
  $ ../../src/main.exe run --release-fast big_fixed.va
  50005000

  $ cat > spawn_many.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const thread = @import("thread")
  > fn work(): i32 { return 42 }
  > fn main(): void | io.IoError {
  >     var total: i64 = 0
  >     for i in 0..1000 {
  >         const h = thread.spawn(work)
  >         const r = h.join()
  >         if @is_error(r) { return }
  >         total += i64(r)
  >         _ = i
  >     }
  >     fmt.println("{}", [total])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run spawn_many.va
  42000
  $ ../../src/main.exe run --release-fast spawn_many.va
  42000
