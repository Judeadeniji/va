(* #[must_consume(using = [...])] gate 1: declaration validation and
   metadata. Flow checking does not read the attribute yet, so these
   tests pin the declaration errors and the metadata reaching MIR,
   not obligation enforcement for user types. *)

let show label source =
  print_endline (label ^ ":");
  Test_harness.print_hir_errors source

let conn finishers body =
  "#[must_consume(using = [" ^ finishers
  ^ "])]\npub struct Conn {\n    fd: i32\n}\n" ^ body

let%expect_test "must_consume valid declarations pass" =
  show "struct, by-value and pointer receivers"
    (conn "close, detach"
       {|pub fn Conn.close(self: Conn): void {
    return
}
pub fn Conn.detach(self: *Conn): i32 {
    return self.fd
}
|});
  show "enum"
    {|#[must_consume(using = [close])]
pub enum Resource {
    File(fd: i32),
    Socket(fd: i32)
}
pub fn Resource.close(self: Resource): void {
    return
}
|};
  show "generic type function"
    {|#[must_consume(using = [deinit])]
pub fn Box(T: type): type {
    return struct { pub value: T }
}
pub fn Box(T: type).deinit(self: Box(T)): void {
    return
}
|};
  show "backdrop-first free function with self receiver"
    {|#[must_consume(using = [wait])]
pub struct Child {
    pid: i64
}
pub fn wait(deadline: i64, self: Child): i64 {
    return deadline + self.pid
}
|};
  [%expect
    {|
    struct, by-value and pointer receivers:
    ok
    enum:
    ok
    generic type function:
    ok
    backdrop-first free function with self receiver:
    ok
    |}]

let%expect_test "must_consume missing finishers yell at the declaration" =
  show "one missing"
    (conn "close, missing"
       {|pub fn Conn.close(self: Conn): void {
    return
}
|});
  show "all missing" (conn "close, detach" "");
  show "field listed" (conn "fd" "");
  show "free function without receiver"
    (conn "helper" {|pub fn helper(fd: i32): void {
    return
}
|});
  show "method on another type"
    (conn "close"
       {|pub struct Other {
    fd: i32
}
pub fn Other.close(self: Other): void {
    return
}
|});
  [%expect
    {|
    one missing:
    E0521: `missing` cannot finish a `Conn` value: no such method is defined in this module. Methods on `Conn` are: close
    all missing:
    E0521: `close` cannot finish a `Conn` value: no such method is defined in this module
    E0521: `detach` cannot finish a `Conn` value: no such method is defined in this module
    field listed:
    E0521: `fd` cannot finish a `Conn` value: `fd` is a field of `Conn`
    free function without receiver:
    E0521: `helper` cannot finish a `Conn` value: it is a free function without a `self` receiver
    method on another type:
    E0521: `close` cannot finish a `Conn` value: it is a method on `Other`, not on `Conn`
    |}]

let%expect_test "must_consume malformed declarations" =
  show "no using" {|#[must_consume]
pub struct Conn {
    fd: i32
}
|};
  show "empty list" (conn "" "");
  show "duplicate"
    (conn "close, close"
       {|pub fn Conn.close(self: Conn): void {
    return
}
|});
  show "positional argument"
    {|#[must_consume(close)]
pub struct Conn {
    fd: i32
}
pub fn Conn.close(self: Conn): void {
    return
}
|};
  show "wrong named argument"
    {|#[must_consume(finish = [close])]
pub struct Conn {
    fd: i32
}
pub fn Conn.close(self: Conn): void {
    return
}
|};
  [%expect
    {|
    no using:
    E0520: #[must_consume] on `Conn` must be written as #[must_consume(using = [close])] naming the methods that finish a `Conn` value
    empty list:
    E0520: #[must_consume] on `Conn` lists no finishers: write #[must_consume(using = [close])] naming the methods that finish a `Conn` value, with at least one method
    duplicate:
    E0520: finisher `close` is listed twice in #[must_consume] on `Conn`
    positional argument:
    E0520: #[must_consume] on `Conn` must be written as #[must_consume(using = [close])] naming the methods that finish a `Conn` value
    wrong named argument:
    E0520: #[must_consume] on `Conn` must be written as #[must_consume(using = [close])] naming the methods that finish a `Conn` value
    |}]

let%expect_test "must_consume ineligible declarations" =
  show "alias"
    {|pub struct Conn {
    fd: i32
}
#[must_consume(using = [close])]
pub type MyConn = Conn
|};
  show "plain function"
    {|#[must_consume(using = [close])]
pub fn close(): void {
    return
}
|};
  show "binding"
    {|#[must_consume(using = [close])]
pub const answer: i32 = 42
|};
  show "error enum"
    {|#[must_consume(using = [close])]
pub enum(error) Failure {
    Bad
}
|};
  [%expect
    {|
    alias:
    E0523: #[must_consume] cannot be declared on type alias `MyConn`: an alias is another name for the original type, so declare it where that type is defined
    plain function:
    E0523: #[must_consume] cannot be declared on function `close`: declare it on the struct or enum it finishes, or on the type function returning one
    binding:
    E0523: #[must_consume] can only be declared on a struct, an enum, or a type function returning one
    error enum:
    E0523: #[must_consume] cannot be declared on error enum `Failure`: declare it on a struct, an enum, or a type function returning one
    |}]

let%expect_test "must_consume finisher signature validation" =
  show "wrong receiver type"
    (conn "close"
       {|pub struct Other {
    fd: i32
}
pub fn close(self: *Other): void {
    return
}
|});
  show "primitive receiver"
    (conn "close" {|pub fn close(self: i32): void {
    return
}
|});
  show "no receiver"
    (conn "close" {|pub fn Conn.close(fd: i32): void {
    return
}
|});
  show "specialization only"
    {|#[must_consume(using = [deinit])]
pub fn Box(T: type): type {
    return struct { pub value: T }
}
pub fn Box(i32).deinit(self: Box(i32)): void {
    return
}
|};
  [%expect
    {|
    wrong receiver type:
    E0522: `close` cannot finish a `Conn` value: its receiver is `self: *Other`, but a finisher for `Conn` must take `self: Conn` or `self: *Conn`
    primitive receiver:
    E0522: `close` cannot finish a `Conn` value: its receiver is `self: i32`, but a finisher for `Conn` must take `self: Conn` or `self: *Conn`
    no receiver:
    E0522: `close` cannot finish a `Conn` value: it has no `self` receiver, so it cannot finish a `Conn` value
    specialization only:
    E0522: finisher `deinit` for generic type `Box` only exists for one specialization, so other instantiations would have no way to finish. Define it for every instantiation, for example `fn Box(T: type).deinit(self: Box(T))`
    |}]

let%expect_test "must_consume metadata reaches MIR" =
  let mir =
    Test_harness.mir_of_string ~target:Test_harness.default_target
      (conn "close, detach"
         {|pub fn Conn.close(self: Conn): void {
    return
}
pub fn Conn.detach(self: *Conn): i32 {
    return self.fd
}
|})
  in
  List.iter
    (fun (d : Va_hir.Hir.must_consume_decl) ->
      print_endline
        (String.concat "." d.mc_path
        ^ " using "
        ^ String.concat ", " d.mc_finishers))
    mir.Va_mir.Mir.mmust_consume;
  [%expect
    {|
    backdrop.CancelSource using close
    backdrop.OwnedBackdrop using close
    main.Conn using close, detach
    thread.JoinHandle using join, detach
    |}]

(* Gate 3: the MIR identity table recognizes allocator owners
   only. Every non-allocator census type is recognized through its
   #[must_consume] declaration metadata instead, proven by the
   per-type flow probes and by compiling each stdlib package; this
   test pins that the table no longer names them. *)
let%expect_test "hardcoded recognition is allocator owners only" =
  let census =
    [
      [ "fs"; "File" ];
      [ "fs"; "FileReader" ];
      [ "fs"; "FileWriter" ];
      [ "process"; "Child" ];
      [ "backdrop"; "CancelSource" ];
      [ "backdrop"; "OwnedBackdrop" ];
      [ "sync"; "Mutex" ];
      [ "sync"; "RwLock" ];
      [ "sync"; "Frozen" ];
      [ "sync"; "Sender" ];
      [ "sync"; "Receiver" ];
      [ "sync"; "BytesSender" ];
      [ "sync"; "BytesReceiver" ];
      [ "sync"; "Once" ];
      [ "sync"; "OnceValue" ];
      [ "sync"; "Semaphore" ];
      [ "sync"; "WaitGroup" ];
      [ "sync"; "Condvar" ];
    ]
  in
  List.iter
    (fun path ->
      print_endline
        (String.concat "." path ^ ": "
        ^ string_of_bool
            (Va_mir.Mir.is_must_consume_ty (Va_hir.Hir.Ty_named path))))
    census;
  print_endline
    ("thread.JoinHandle: "
    ^ string_of_bool
        (Va_mir.Mir.is_must_consume_ty
           (Va_hir.Hir.Ty_join_handle Va_hir.Hir.Ty_void)));
  [%expect
    {|
    fs.File: false
    fs.FileReader: false
    fs.FileWriter: false
    process.Child: false
    backdrop.CancelSource: false
    backdrop.OwnedBackdrop: false
    sync.Mutex: false
    sync.RwLock: false
    sync.Frozen: false
    sync.Sender: false
    sync.Receiver: false
    sync.BytesSender: false
    sync.BytesReceiver: false
    sync.Once: false
    sync.OnceValue: false
    sync.Semaphore: false
    sync.WaitGroup: false
    sync.Condvar: false
    thread.JoinHandle: false
    |}]
