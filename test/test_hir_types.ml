let%expect_test "typed declarations optionals error unions slices" =
  Test_harness.print_hir
    {|struct Point { x: i32, y: i32 }
enum Shape {
    Circle(radius: f64),
    Empty,
}
enum(error) FileError {
    NotFound,
    Denied,
}
fn area(p: Point): i32 { return p.x * p.y }
fn maybe(flag: bool): ?i32 {
    return if flag { 42 } else { null }
}
fn load(ok: bool): i32 | FileError {
    return if ok { 7 } else { FileError.NotFound }
}
fn total(xs: []i32): usize { return xs.len }
fn main(): i32 {
    const p = Point { x: 6, y: 7 }
    return area(p)
}
|};
  [%expect
    {|
    (module main
    (struct Point (x: i32 y: i32))
    (enum Shape (Circle(radius: f64) Empty))
    (enum(error) FileError (NotFound Denied))
    (fn area (p: Point): i32 (block: void (return (: (binary * (: (field (: (name p) Point) x) i32) (: (field (: (name p) Point) y) i32)) i32))))
    (fn maybe (flag: bool): ?i32 (block: void (return (: (if (: (name flag) bool) (block: i32 (: (literal 42) i32)) (else (block: ?i32 (: null ?i32)))) ?i32))))
    (fn load (ok: bool): (i32 | FileError) (block: void (return (: (if (: (name ok) bool) (block: i32 (: (literal 7) i32)) (else (block: FileError (: (name FileError.NotFound) FileError)))) (i32 | FileError)))))
    (fn total (xs: []i32): usize (block: void (return (: (field (: (name xs) []i32) len) usize))))
    (fn main (): i32 (block: void (const p: Point = (: (record Point (x (: (literal 6) i32)) (y (: (literal 7) i32))) Point)) (return (: (call (: (name area) (fn (p: Point): i32)) (: (name p) Point)) i32)))))
    |}]

let%expect_test "switch payloads and optional capture" =
  Test_harness.print_hir
    {|enum Shape {
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Empty,
}
fn score(s: Shape): f64 {
    return switch s {
        case Shape.Circle => |radius| { radius }
        case Shape.Rect => |w, h| { w + h }
        case Shape.Empty { 0.0 }
    }
}
fn unwrap_or_zero(maybe: ?i32): i32 {
    return if (maybe) |value| { value } else { 0 }
}
fn fallback(maybe: ?i32): i32 { return maybe || 0 }
|};
  [%expect
    {|
    (module main
    (enum Shape (Circle(radius: f64) Rect(w: f64 h: f64) Empty))
    (fn score (s: Shape): f64 (block: void (return (: (switch (: (name s) Shape) (case Shape.Circle |radius: f64| (block: f64 (: (name radius) f64))) (case Shape.Rect |w: f64 h: f64| (block: f64 (: (binary + (: (name w) f64) (: (name h) f64)) f64))) (case Shape.Empty (block: f64 (: (literal 0.0) f64)))) f64))))
    (fn unwrap_or_zero (maybe: ?i32): i32 (block: void (return (: (if (: (name maybe) ?i32) |value| (block: i32 (: (name value) i32)) (else (block: i32 (: (literal 0) i32)))) i32))))
    (fn fallback (maybe: ?i32): i32 (block: void (return (: (binary || (: (name maybe) ?i32) (: (literal 0) i32)) i32)))))
    |}]

let%expect_test "vtable interfaces fmt and join handle" =
  Test_harness.print_hir
    {|const mem = @import("mem")
const io = @import("io")
const fmt = @import("fmt")
const thread = @import("thread")
const backdrop = @import("backdrop")
fn read_once(bd: backdrop.Backdrop, r: io.Reader, buf: []u8): usize | io.IoError | backdrop.BackdropError {
    return r.read(bd, buf)?
}
fn write_once(bd: backdrop.Backdrop, w: io.Writer, data: []u8): usize | io.IoError | backdrop.BackdropError {
    return w.write(bd, data)?
}
fn alloc_once(a: mem.Allocator): [*]u8 | mem.AllocError {
    return a.alloc(a.ctx, 16, 8)?
}
fn greet(name: str, count: i32): void | io.IoError {
    fmt.println("hello {name}")?
    return fmt.println("count {0:d}", [count])?
}
fn render(count: i32): str {
    return fmt.frame_print("count={count}")
}
fn consume(h: thread.JoinHandle(i32)): i32 | thread.PanicError {
    return h.join()?
}
fn detach(h: thread.JoinHandle(i32)): void {
    h.detach()
}
fn spawn_value(): i32 | thread.PanicError {
    const handle = thread.spawn(fn(x: i32): i32 { return x }, [42])
    return handle.join()?
}
|};
  [%expect
    {|
    (module main
    (const mem: (module mem) = (: (intrinsic @import (: (literal "mem") str)) (module mem)))
    (const io: (module io) = (: (intrinsic @import (: (literal "io") str)) (module io)))
    (const fmt: (module fmt) = (: (intrinsic @import (: (literal "fmt") str)) (module fmt)))
    (const thread: (module thread) = (: (intrinsic @import (: (literal "thread") str)) (module thread)))
    (const backdrop: (module backdrop) = (: (intrinsic @import (: (literal "backdrop") str)) (module backdrop)))
    (fn read_once (bd: backdrop.Backdrop r: io.Reader buf: []u8): (usize | io.IoError | backdrop.BackdropError) (block: void (return (: (propagate (: (method-call (: (field (: (name r) io.Reader) read) (fn (bd: backdrop.Backdrop buf: []u8): (usize | io.IoError | backdrop.BackdropError))) (: (name r) io.Reader) (: (name bd) backdrop.Backdrop) (: (name buf) []u8)) (usize | io.IoError | backdrop.BackdropError))) usize))))
    (fn write_once (bd: backdrop.Backdrop w: io.Writer data: []u8): (usize | io.IoError | backdrop.BackdropError) (block: void (return (: (propagate (: (method-call (: (field (: (name w) io.Writer) write) (fn (bd: backdrop.Backdrop data: []const u8): (usize | io.IoError | backdrop.BackdropError))) (: (name w) io.Writer) (: (name bd) backdrop.Backdrop) (: (name data) []u8)) (usize | io.IoError | backdrop.BackdropError))) usize))))
    (fn alloc_once (a: mem.Allocator): ([*]u8 | mem.AllocError) (block: void (return (: (propagate (: (method-call (: (field (: (name a) mem.Allocator) alloc) (fn (ctx: *u8 len: usize align: usize): ([*]u8 | mem.AllocError))) (: (name a) mem.Allocator) (: (field (: (name a) mem.Allocator) ctx) *u8) (: (literal 16) usize) (: (literal 8) usize)) ([*]u8 | mem.AllocError))) [*]u8))))
    (fn greet (name: str count: i32): (void | io.IoError) (block: void (: (propagate (: (fmt-call (: (name fmt.println) (fn ( ...): (void | io.IoError))) (: (literal "hello {name}") str) name: (: (name name) str)) (void | io.IoError))) void) (return (: (propagate (: (fmt-call (: (name fmt.println) (fn ( ...): (void | io.IoError))) (: (literal "count {0:d}") str) (: (list (: (name count) i32)) [i32])) (void | io.IoError))) void))))
    (fn render (count: i32): str (block: void (return (: (fmt-call (: (name fmt.frame_print) (fn ( ...): str)) (: (literal "count={count}") str) count: (: (name count) i32)) str))))
    (fn consume (h: thread.JoinHandle(i32)): (i32 | thread.PanicError) (block: void (return (: (propagate (: (method-call (: (field (: (name h) thread.JoinHandle(i32)) join) (fn (): (i32 | thread.PanicError))) (: (name h) thread.JoinHandle(i32))) (i32 | thread.PanicError))) i32))))
    (fn detach (h: thread.JoinHandle(i32)): void (block: void (: (method-call (: (field (: (name h) thread.JoinHandle(i32)) detach) (fn (): void)) (: (name h) thread.JoinHandle(i32))) void)))
    (fn spawn_value (): (i32 | thread.PanicError) (block: void (const handle: thread.JoinHandle(i32) = (: (call (: (name thread.spawn) (fn (f: (fn (x: i32): i32) args: [i32]): thread.JoinHandle(i32))) (: (closure (fn (x: i32): i32) (x: i32) (block: void (return (: (name x) i32)))) (fn (x: i32): i32)) (: (list (: (literal 42) i32)) [i32])) thread.JoinHandle(i32))) (return (: (propagate (: (method-call (: (field (: (name handle) thread.JoinHandle(i32)) join) (fn (): (i32 | thread.PanicError))) (: (name handle) thread.JoinHandle(i32))) (i32 | thread.PanicError))) i32)))))
    |}]

let%expect_test "methods conversions rest and shadowing" =
  Test_harness.print_hir
    {|struct Point { x: i32, y: i32 }
fn length(self: *Point): i32 { return self.x }
fn measure(p: Point): i32 { return p.length() }
fn widen(x: i32): i64 { return i64(x) }
fn count(...xs: i32): usize { return xs.len }
fn count_values(xs: []i32): usize { return count(...xs) }
fn count_literal(): usize { return count(1, 2, 3) }
fn shadow(x: i32): i32 {
    const y = x + 1
    return {
        const y: i32 = y + 1
        y
    }
}
fn set_first(xs: []u8): void {
    xs[0] = 65
}
|};
  [%expect
    {|
    (module main
    (struct Point (x: i32 y: i32))
    (fn length (self: *Point): i32 (block: void (return (: (field (: (name self) *Point) x) i32))))
    (fn measure (p: Point): i32 (block: void (return (: (method-call (: (field (: (name p) Point) length) (fn (self: *Point): i32)) (: (name p) Point)) i32))))
    (fn widen (x: i32): i64 (block: void (return (: (convert (: (type i64) type) (: (name x) i32)) i64))))
    (fn count (...xs: []const i32): usize (block: void (return (: (field (: (name xs) []const i32) len) usize))))
    (fn count_values (xs: []i32): usize (block: void (return (: (call (: (name count) (fn (...xs: []const i32): usize)) ...(: (name xs) []i32)) usize))))
    (fn count_literal (): usize (block: void (return (: (call (: (name count) (fn (...xs: []const i32): usize)) (: (literal 1) i32) (: (literal 2) i32) (: (literal 3) i32)) usize))))
    (fn shadow (x: i32): i32 (block: void (const y: i32 = (: (binary + (: (name x) i32) (: (literal 1) i32)) i32)) (return (: (block: i32 (const y: i32 = (: (binary + (: (name y) i32) (: (literal 1) i32)) i32)) (: (name y) i32)) i32))))
    (fn set_first (xs: []u8): void (block: void (assign = (: (index (: (name xs) []u8) (: (literal 0) usize)) u8) (: (literal 65) u8)))))
    |}]

let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "array length byte-size bound" =
  show "negative length" {|fn f(xs: [-1]u8): i32 { return 0 }
|};
  show "over old count cap, small elements"
    {|fn f(xs: [100000001]u8): i32 { return 0 }
|};
  show "large elements within byte bound"
    {|fn f(xs: [100000000]u64): i32 { return 0 }
|};
  show "over byte bound"
    {|fn f(xs: [2000000000000000000]u64): i32 { return 0 }
|};
  show "nested arrays multiply"
    {|fn f(xs: [2000000000][2000000000]u64): i32 { return 0 }
|};
  show "zero length" {|fn f(xs: [0]u8): i32 { return 0 }
|};
  show "comptime const over old cap"
    {|comptime const N = 100000001
fn f(xs: [N]u8): i32 { return 0 }
|};
  show "literal too large to represent"
    {|fn f(xs: [99999999999999999999999999999999999999999999999]u8): i32 { return 0 }
|};
  show "comptime const literal too large to represent"
    {|comptime const N = 99999999999999999999999999999999999999999999999
fn f(xs: [N]u8): i32 { return 0 }
|};
  show "runtime length" {|fn f(n: i32): i32 { var xs: [n]u8
 return 0 }
|};
  show "length one past i64 max"
    {|fn f(xs: [9223372036854775808]u8): i32 { return 0 }
|};
  show "length at i64 min"
    {|fn f(xs: [-9223372036854775808]u8): i32 { return 0 }
|};
  [%expect
    {|
    negative length:
    E0318: array length -1 is negative: a length must be 0 or more
    over old count cap, small elements:
    ok
    large elements within byte bound:
    ok
    over byte bound:
    E0318: array is too large: 2000000000000000000 elements of 8 bytes each exceed the maximum object size of 9223372036854775807 bytes
    nested arrays multiply:
    E0318: array is too large: 2000000000 elements of 16000000000 bytes each exceed the maximum object size of 9223372036854775807 bytes
    zero length:
    ok
    comptime const over old cap:
    ok
    literal too large to represent:
    E0318: array length cannot be computed: integer literal 99999999999999999999999999999999999999999999999 does not fit in i64, the range of compile-time integer values
    comptime const literal too large to represent:
    E0318: comptime const `N` cannot be computed at compile time: integer literal 99999999999999999999999999999999999999999999999 does not fit in i64, the range of compile-time integer values
    E0306: integer literal 99999999999999999999999999999999999999999999999 does not fit in u64
    runtime length:
    E0318: array length must be a compile-time constant: use a literal, a `comptime const`, or a comptime parameter
    length one past i64 max:
    E0318: array length cannot be computed: integer literal 9223372036854775808 does not fit in i64, the range of compile-time integer values
    length at i64 min:
    E0318: array length -9223372036854775808 is negative: a length must be 0 or more
    |}]

let%expect_test "const place writes are rejected at any step" =
  let show label source =
    print_endline (label ^ ":");
    Test_harness.print_hir_errors source
  in
  show "immutable slice field write"
    {|struct Slot { pub used: bool, pub value: i32 }
fn bad(): i32 {
    var buf: [2]Slot
    var view: []const Slot = buf[0..2]
    view[0].used = true
    return 0
}
|};
  show "const nested field write"
    {|struct Inner { pub x: i32 }
struct Slot { pub inner: Inner }
fn bad(): i32 {
    const s = Slot { inner: Inner { x: 1 } }
    s.inner.x = 9
    return s.inner.x
}
|};
  [%expect
    {|
    immutable slice field write:
    E0307: assignment through an immutable slice is not allowed
    const nested field write:
    E0307: field assignment on immutable binding `s`
    |}]
