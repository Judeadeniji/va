Deferred pointer-receiver cleanup finishes the binding's current state,
while plain reads snapshot at registration.

  $ cat > main.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn run(): void | error {
  >     var state = mem.heap.gpa()
  >     defer {
  >         const leaks = unsafe { state.deinit() }
  >         _ = fmt.eprintln("defer leaks {}", [leaks])
  >     }
  >     const alloc = state.allocator()
  >     var xs: collections.List(i64) = collections.List(i64).init(alloc)
  >     defer unsafe { xs.deinit() }
  >     var x = 1
  >     defer { _ = fmt.println("snapshot x {}", [x]) }
  >     x += 1
  >     var i: i64 = 0
  >     while i < 100 {
  >         xs.push(i)?
  >         i += 1
  >     }
  >     fmt.println("len {} x {}", [xs.len(), x])?
  > }
  > fn main(): i32 {
  >     const r = run()
  >     if @is_error(r) { return 1 }
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe run main.va; echo exit=$?
  len 100 x 2
  snapshot x 1
  defer leaks 0
  exit=0
