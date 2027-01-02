Fixed-storage containers: FixedList, FixedMap, FixedString, and
FixedBytes write into a caller-provided buffer, cannot grow past
it, are copyable with no deinit obligation, and convert to the
owning List, Map, and String with to_owned(alloc). The owning
types have no buffer constructor, and a fixed value is not the
owning type.

  $ cat > fixed.va <<'EOF'
  > const fmt = @import("fmt")
  > const mem = @import("mem")
  > const collections = @import("collections")
  > fn main(): void | error {
  >     var storage: [8192]u8
  >     var fixed = mem.heap.fixed(storage[0..8192])
  >     defer unsafe { fixed.deinit() }
  >     const alloc = fixed.allocator()
  >     var buf: [3]i32
  >     var xs: collections.FixedList(i32) = .on_buf(buf[0..3])
  >     xs.append([1, 2, 3])?
  >     fmt.println("full {} len {} cap {}", [@is_error(xs.push(4)), xs.len(), xs.cap()])?
  >     var copy = xs
  >     fmt.println("copy {} pop {}", [copy.get(0).?, copy.pop().?])?
  >     var owned: collections.List(i32) = xs.to_owned(alloc)?
  >     defer unsafe { owned.deinit() }
  >     owned.push(4)?
  >     fmt.println("owned {} {} fixed {}", [owned.len(), owned.get(3).?, xs.len()])?
  >     var sbuf: [8]u8
  >     var s = unsafe { collections.FixedString.on_buf(sbuf[0..8]) }
  >     s.push_str("hello")?
  >     fmt.println("str {} err {}", [s.as_str(), @is_error(s.push_str("world!"))])?
  >     var os = s.to_owned(alloc)?
  >     defer unsafe { os.deinit() }
  >     os.push_str(" owned")?
  >     fmt.println("owned str {}", [os.as_str()])?
  >     var entries: [8]collections.Entry(i64, i64)
  >     var m: collections.FixedMap(i64, i64) = collections.FixedMap(i64, i64).int_on_buf(entries[0..8])
  >     var i: i64 = 0
  >     while i < 5 {
  >         m.put(i, i * 2)?
  >         i = i + 1
  >     }
  >     fmt.println("map err {} replace {}", [@is_error(m.put(99, 1)), @is_error(m.put(1, 42))])?
  >     var om: collections.Map(i64, i64) = m.to_owned(alloc)?
  >     defer unsafe { om.deinit() }
  >     om.put(99, 1)?
  >     fmt.println("owned map {} {} fixed {}", [om.get(1).?, om.get(99).?, m.len()])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run fixed.va 2>/dev/null; echo exit=$?
  full true len 3 cap 3
  copy 1 pop 3
  owned 4 4 fixed 3
  str hello err true
  owned str hello owned
  map err true replace false
  owned map 42 1 fixed 5
  exit=0

The old buffer constructors on the owning types are gone, a fixed
value does not convert to the owning type implicitly, and
FixedString.on_buf still requires unsafe:

  $ cat > old_ctor.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): void {
  >     var buf: [4]i32
  >     var xs = collections.List(i32).on_buf(buf[0..4])
  >     _ = xs
  > }
  > EOF
  $ ../../src/main.exe check old_ctor.va 2>/dev/null; echo exit=$?
  exit=1
  $ cat > mismatch.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): void {
  >     var buf: [4]i32
  >     var xs: collections.List(i32) = collections.FixedList(i32).on_buf(buf[0..4])
  >     _ = xs
  > }
  > EOF
  $ ../../src/main.exe check mismatch.va 2>&1 | grep -am 1 -o 'expected List(i32), found FixedList(i32)'
  expected List(i32), found FixedList(i32)
  $ cat > fixed_string_safe.va <<'EOF'
  > const collections = @import("collections")
  > fn main(): void {
  >     var buf: [4]u8
  >     var s = collections.FixedString.on_buf(buf[0..4])
  >     _ = s
  > }
  > EOF
  $ ../../src/main.exe check fixed_string_safe.va 2>&1 | grep -ac 'error\[E0400\]'
  1

A must-consume handle still cannot be a fixed element, key, or
value:

  $ cat > fixed_handles.va <<'EOF'
  > const collections = @import("collections")
  > const backdrop = @import("backdrop")
  > pub fn a(xs: collections.FixedList(backdrop.CancelSource)): void { }
  > pub fn b(m: collections.FixedMap(i64, backdrop.CancelSource)): void { }
  > pub fn c(m: collections.FixedMap(backdrop.OwnedBackdrop, i64)): void { }
  > pub fn main(): i32 { return 0 }
  > EOF
  $ ../../src/main.exe check fixed_handles.va 2>&1 | grep -ac 'error\[E0517\]'
  3
