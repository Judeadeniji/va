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
fn area(p: Point): i32 { p.x * p.y }
fn maybe(flag: bool): ?i32 {
    if flag { 42 } else { null }
}
fn load(ok: bool): i32 | FileError {
    if ok { 7 } else { FileError.NotFound }
}
fn total(xs: []i32): usize { xs.len }
fn main(): i32 {
    p = Point { x: 6, y: 7 }
    area(p)
}
|};
  [%expect
    {|
    (module main
    (struct Point (x: i32 y: i32))
    (enum Shape (Circle(radius: f64) Empty))
    (enum(error) FileError (NotFound Denied))
    (fn area (p: Point): i32 (block: i32 (: (binary * (: (field (: (name p) Point) x) i32) (: (field (: (name p) Point) y) i32)) i32)))
    (fn maybe (flag: bool): ?i32 (block: ?i32 (: (if (: (name flag) bool) (block: i32 (: (literal 42) i32)) (else (block: ?i32 (: null ?i32)))) ?i32)))
    (fn load (ok: bool): (i32 | FileError) (block: (i32 | FileError) (: (if (: (name ok) bool) (block: i32 (: (literal 7) i32)) (else (block: FileError (: (name FileError.NotFound) FileError)))) (i32 | FileError))))
    (fn total (xs: []i32): usize (block: usize (: (field (: (name xs) []i32) len) usize)))
    (fn main (): i32 (block: i32 (bind p: Point = (: (record Point (x (: (literal 6) i32)) (y (: (literal 7) i32))) Point)) (: (call (: (name area) (fn (p: Point): i32)) (: (name p) Point)) i32))))
    |}]

let%expect_test "switch payloads and optional capture" =
  Test_harness.print_hir
    {|enum Shape {
    Circle(radius: f64),
    Rect(w: f64, h: f64),
    Empty,
}
fn score(s: Shape): f64 {
    switch s {
        case Shape.Circle => |radius| { radius }
        case Shape.Rect => |w, h| { w + h }
        case Shape.Empty { 0.0 }
    }
}
fn unwrap_or_zero(maybe: ?i32): i32 {
    if (maybe) |value| { value } else { 0 }
}
fn fallback(maybe: ?i32): i32 { maybe || 0 }
|};
  [%expect
    {|
    (module main
    (enum Shape (Circle(radius: f64) Rect(w: f64 h: f64) Empty))
    (fn score (s: Shape): f64 (block: f64 (: (switch (: (name s) Shape) (case Shape.Circle |radius: f64| (block: f64 (: (name radius) f64))) (case Shape.Rect |w: f64 h: f64| (block: f64 (: (binary + (: (name w) f64) (: (name h) f64)) f64))) (case Shape.Empty (block: f64 (: (literal 0.0) f64)))) f64)))
    (fn unwrap_or_zero (maybe: ?i32): i32 (block: i32 (: (if (: (name maybe) ?i32) |value| (block: i32 (: (name value) i32)) (else (block: i32 (: (literal 0) i32)))) i32)))
    (fn fallback (maybe: ?i32): i32 (block: i32 (: (binary || (: (name maybe) ?i32) (: (literal 0) i32)) i32))))
    |}]

let%expect_test "vtable interfaces fmt and join handle" =
  Test_harness.print_hir
    {|const mem = @import("mem")
const io = @import("io")
const fmt = @import("fmt")
const thread = @import("thread")
fn read_once(r: io.Reader, buf: []u8): usize | io.IoError {
    r.read(buf)?
}
fn write_once(w: io.Writer, data: []u8): usize | io.IoError {
    w.write(data)?
}
fn alloc_once(a: mem.Allocator): [*]u8 | mem.AllocError {
    a.alloc(16, 8)?
}
fn greet(name: str, count: i32): void | io.IoError {
    fmt.println("hello {name}")?
    fmt.println("count {0:d}", [count])?
}
fn render(count: i32): str {
    fmt.frame_print("count={count}")
}
fn consume(h: thread.JoinHandle(i32)): i32 | thread.PanicError {
    h.join()?
}
fn detach(h: thread.JoinHandle(i32)): void {
    h.detach()
}
fn spawn_value(): i32 | thread.PanicError {
    handle = thread.spawn(fn(x: i32): i32 { x }, [42])
    handle.join()?
}
|};
  [%expect
    {|
    (module main
    (const mem: (module mem) = (: (intrinsic @import (: (literal "mem") str)) (module mem)))
    (const io: (module io) = (: (intrinsic @import (: (literal "io") str)) (module io)))
    (const fmt: (module fmt) = (: (intrinsic @import (: (literal "fmt") str)) (module fmt)))
    (const thread: (module thread) = (: (intrinsic @import (: (literal "thread") str)) (module thread)))
    (fn read_once (r: io.Reader buf: []u8): (usize | io.IoError) (block: usize (: (propagate (: (method-call (: (field (: (name r) io.Reader) read) (fn (buf: []u8): (usize | io.IoError))) (: (name r) io.Reader) (: (name buf) []u8)) (usize | io.IoError))) usize)))
    (fn write_once (w: io.Writer data: []u8): (usize | io.IoError) (block: usize (: (propagate (: (method-call (: (field (: (name w) io.Writer) write) (fn (data: []const u8): (usize | io.IoError))) (: (name w) io.Writer) (: (name data) []u8)) (usize | io.IoError))) usize)))
    (fn alloc_once (a: mem.Allocator): ([*]u8 | mem.AllocError) (block: [*]u8 (: (propagate (: (method-call (: (field (: (name a) mem.Allocator) alloc) (fn (len: usize align: usize): ([*]u8 | mem.AllocError))) (: (name a) mem.Allocator) (: (literal 16) usize) (: (literal 8) usize)) ([*]u8 | mem.AllocError))) [*]u8)))
    (fn greet (name: str count: i32): (void | io.IoError) (block: void (: (propagate (: (fmt-call (: (name fmt.println) (fn ( ...): (void | io.IoError))) (: (literal "hello {name}") str)) (void | io.IoError))) void) (: (propagate (: (fmt-call (: (name fmt.println) (fn ( ...): (void | io.IoError))) (: (literal "count {0:d}") str) (: (list (: (name count) i32)) [1]i32)) (void | io.IoError))) void)))
    (fn render (count: i32): str (block: str (: (fmt-call (: (name fmt.frame_print) (fn ( ...): str)) (: (literal "count={count}") str)) str)))
    (fn consume (h: thread.JoinHandle(i32)): (i32 | thread.PanicError) (block: i32 (: (propagate (: (method-call (: (field (: (name h) thread.JoinHandle(i32)) join) (fn (): (i32 | thread.PanicError))) (: (name h) thread.JoinHandle(i32))) (i32 | thread.PanicError))) i32)))
    (fn detach (h: thread.JoinHandle(i32)): void (block: void (: (method-call (: (field (: (name h) thread.JoinHandle(i32)) detach) (fn (): void)) (: (name h) thread.JoinHandle(i32))) void)))
    (fn spawn_value (): (i32 | thread.PanicError) (block: i32 (bind handle: thread.JoinHandle(i32) = (: (call (: (field (: (name thread) (module thread)) spawn) (fn (f: (fn (x: i32): i32) args: [1]i32): thread.JoinHandle(i32))) (: (closure (fn (x: i32): i32) (x: i32) (block: i32 (: (name x) i32))) (fn (x: i32): i32)) (: (list (: (literal 42) i32)) [1]i32)) thread.JoinHandle(i32))) (: (propagate (: (method-call (: (field (: (name handle) thread.JoinHandle(i32)) join) (fn (): (i32 | thread.PanicError))) (: (name handle) thread.JoinHandle(i32))) (i32 | thread.PanicError))) i32))))
    |}]

let%expect_test "methods conversions rest and shadowing" =
  Test_harness.print_hir
    {|struct Point { x: i32, y: i32 }
fn length(self: *Point): i32 { self.x }
fn measure(p: Point): i32 { p.length() }
fn widen(x: i32): i64 { i64(x) }
fn bytes(s: str): []u8 { []u8(s) }
fn count(...xs: i32): usize { xs.len }
fn count_values(xs: []i32): usize { count(...xs) }
fn count_literal(): usize { count(1, 2, 3) }
fn shadow(x: i32): i32 {
    y = x + 1
    {
        y: i32 = y + 1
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
    (fn length (self: *Point): i32 (block: i32 (: (field (: (name self) *Point) x) i32)))
    (fn measure (p: Point): i32 (block: i32 (: (method-call (: (field (: (name p) Point) length) (fn (self: *Point): i32)) (: (name p) Point)) i32)))
    (fn widen (x: i32): i64 (block: i64 (: (convert (: (type i64) type) (: (name x) i32)) i64)))
    (fn bytes (s: str): []u8 (block: []u8 (: (convert (: (type []u8) type) (: (name s) str)) []u8)))
    (fn count (...xs: []const i32): usize (block: usize (: (field (: (name xs) []const i32) len) usize)))
    (fn count_values (xs: []i32): usize (block: usize (: (call (: (name count) (fn (...xs: []const i32): usize)) ...(: (name xs) []i32)) usize)))
    (fn count_literal (): usize (block: usize (: (call (: (name count) (fn (...xs: []const i32): usize)) (: (literal 1) i32) (: (literal 2) i32) (: (literal 3) i32)) usize)))
    (fn shadow (x: i32): i32 (block: i32 (bind y: i32 = (: (binary + (: (name x) i32) (: (literal 1) i32)) i32)) (: (block: i32 (bind y: i32 = (: (binary + (: (name y) i32) (: (literal 1) i32)) i32)) (: (name y) i32)) i32)))
    (fn set_first (xs: []u8): void (block: void (assign = (: (index (: (name xs) []u8) (: (literal 0) usize)) u8) (: (literal 65) u8)))))
    |}]
