(* #[synchronized] v1: stdlib-only attribute, compiler-validated
   complete safe interface. The fixture module is named "backdrop"
   to stand in for a standard library package identity, which the
   driver only assigns to real stdlib sources. *)

let fixture body =
  "extern \"c\" fn __va_test_touch(node: *u8): void\n"
  ^ "#[synchronized]\n\
     pub struct Handle {\n\
    \    node: *u8,\n\
    \    reserved: *u8\n\
     }\n" ^ body

let show_stdlib label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors_named ~name:"backdrop" source

let show_user label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let%expect_test "synchronized valid interface passes" =
  show_stdlib "valid"
    (fixture
       {|pub(package) fn handle_close(self: Handle): void {
    unsafe { __va_test_touch(self.node) }
    return
}
pub(package) fn handle_clone(self: Handle): Handle {
    unsafe { __va_test_touch(self.node) }
    return self
}
pub(package) fn handle_is_live(self: Handle): bool {
    return true
}
|});
  [%expect {|
    valid:
    ok
    |}]

let%expect_test "synchronized rejected outside stdlib and with args" =
  show_user "user type"
    (fixture
       {|pub(package) fn handle_close(self: Handle): void {
    unsafe { __va_test_touch(self.node) }
    return
}
|});
  show_stdlib "with args"
    {|#[synchronized(1)]
pub struct Handle {
    node: *u8
}
|};
  show_stdlib "on fn"
    {|#[synchronized]
pub fn handle_close(): void {
    return
}
|};
  [%expect
    {|
    user type:
    E0300: #[synchronized] is only allowed on standard library types in this version: a user type cannot claim internally synchronized thread transfer yet. Share through a standard library synchronized type, or keep the value in one thread
    with args:
    E0300: #[synchronized] takes no arguments
    on fn:
    E0300: attribute #[synchronized] is not allowed on fn
    |}]

let%expect_test "synchronized interface breaks fail naming the method" =
  show_stdlib "public field"
    {|#[synchronized]
pub struct Handle {
    pub node: *u8
}
|};
  show_stdlib "returns pointer"
    (fixture
       {|pub(package) fn handle_leak(self: Handle): *u8 {
    return self.node
}
|});
  show_stdlib "returns slice"
    (fixture
       {|pub(package) fn handle_bytes(self: Handle): []u8 {
    return []
}
|});
  show_stdlib "dereferences node"
    (fixture
       {|pub(package) fn handle_peek(self: Handle): u8 {
    return unsafe { *self.node }
}
|});
  show_stdlib "helper dereferences node"
    (fixture
       {|fn poke(p: *u8): void {
    unsafe { *p = 1 }
    return
}
pub(package) fn handle_poke(self: Handle): void {
    poke(self.node)
    return
}
|});
  show_stdlib "mutable global"
    (fixture
       {|var counter: i32 = 0
pub(package) fn handle_count(self: Handle): i32 {
    return unsafe { counter }
}
|});
  show_stdlib "free function leaks"
    (fixture {|pub fn leak(handle: Handle): *u8 {
    return handle.node
}
|});
  [%expect
    {|
    public field:
    E0516: #[synchronized] type `Handle` has a public field `node`: every field of a synchronized type must be private, so no safe code can reach its internal state directly
    returns pointer:
    E0516: method `Handle.leak` breaks #[synchronized] type `Handle`: it returns a pointer, slice, or reference into internal state. The type loses its internally synchronized classification until the method is fixed; there is no grandfathering
    returns slice:
    E0516: method `Handle.bytes` breaks #[synchronized] type `Handle`: it returns a pointer, slice, or reference into internal state. The type loses its internally synchronized classification until the method is fixed; there is no grandfathering
    dereferences node:
    E0516: method `Handle.peek` breaks #[synchronized] type `Handle`: the compiler cannot classify it as internally synchronized or touching no shared state, because it dereferences a pointer. The type loses its internally synchronized classification until the method is fixed; there is no grandfathering
    helper dereferences node:
    E0516: method `Handle.poke` breaks #[synchronized] type `Handle`: the compiler cannot classify it as internally synchronized or touching no shared state, because it assigns through a place derived from the receiver. The type loses its internally synchronized classification until the method is fixed; there is no grandfathering
    mutable global:
    E0516: method `Handle.count` breaks #[synchronized] type `Handle`: the compiler cannot classify it as internally synchronized or touching no shared state, because it accesses the mutable module global `counter`. The type loses its internally synchronized classification until the method is fixed; there is no grandfathering
    free function leaks:
    E0516: method `leak` breaks #[synchronized] type `Handle`: it returns a pointer, slice, or reference into internal state. The type loses its internally synchronized classification until the method is fixed; there is no grandfathering
    |}]
