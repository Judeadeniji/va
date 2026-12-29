open Va_base
open Va_driver

let target arch os = { Target.default with arch; os }
let linux_x86_64 = target Target.X86_64 Target.Linux
let linux_aarch64 = target Target.Aarch64 Target.Linux
let macos_aarch64 = target Target.Aarch64 Target.Macos
let freebsd_x86_64 = target Target.X86_64 Target.Freebsd
let windows_x86_64 = target Target.X86_64 Target.Windows
let freestanding_wasm32 = target Target.Wasm32 Target.Freestanding
let wasi_wasm32 = target Target.Wasm32 Target.Wasi

let accept target path =
  Printf.sprintf "%s -> %b" path (Discovery.accepts target path)

let%expect_test "suffixes_for excludes _unix on non-unix targets" =
  List.iter
    (fun t -> print_endline (String.concat " " (Discovery.suffixes_for t)))
    [ linux_x86_64; windows_x86_64; freestanding_wasm32; wasi_wasm32 ];
  [%expect
    {|
    _linux_x86_64.va _linux.va _x86_64.va _unix_x86_64.va _unix.va .va
    _windows_x86_64.va _windows.va _x86_64.va .va
    _freestanding_wasm32.va _freestanding.va _wasm32.va .va
    _wasi_wasm32.va _wasi.va _wasm32.va .va |}]

let%expect_test "os suffixes" =
  List.iter
    (fun path -> print_endline (accept linux_x86_64 path))
    [
      "main.va";
      "fs_linux.va";
      "fs_macos.va";
      "fs_windows.va";
      "fs_freebsd.va";
      "fs_freestanding.va";
      "src/io/fs_linux.va";
      "src/io/fs_windows.va";
      "README.md";
      "fs_linux.txt";
    ];
  [%expect
    {|
    main.va -> true
    fs_linux.va -> true
    fs_macos.va -> false
    fs_windows.va -> false
    fs_freebsd.va -> false
    fs_freestanding.va -> false
    src/io/fs_linux.va -> true
    src/io/fs_windows.va -> false
    README.md -> false
    fs_linux.txt -> false |}]

let%expect_test "arch and composite suffixes" =
  List.iter
    (fun (t, path) -> print_endline (accept t path))
    [
      (linux_x86_64, "simd_x86_64.va");
      (linux_aarch64, "simd_x86_64.va");
      (windows_x86_64, "simd_x86_64.va");
      (linux_x86_64, "sys_linux_x86_64.va");
      (linux_x86_64, "sys_windows_x86_64.va");
      (linux_aarch64, "sys_linux_x86_64.va");
      (windows_x86_64, "sys_windows_x86_64.va");
      (linux_x86_64, "sys_windows_aarch64.va");
    ];
  [%expect
    {|
    simd_x86_64.va -> true
    simd_x86_64.va -> false
    simd_x86_64.va -> true
    sys_linux_x86_64.va -> true
    sys_windows_x86_64.va -> false
    sys_linux_x86_64.va -> false
    sys_windows_x86_64.va -> true
    sys_windows_aarch64.va -> false |}]

let%expect_test "unix suffixes" =
  let paths = [ "backend_unix.va"; "backend_unix_x86_64.va" ] in
  List.iter
    (fun t -> List.iter (fun path -> print_endline (accept t path)) paths)
    [
      linux_x86_64;
      macos_aarch64;
      freebsd_x86_64;
      windows_x86_64;
      freestanding_wasm32;
    ];
  [%expect
    {|
    backend_unix.va -> true
    backend_unix_x86_64.va -> true
    backend_unix.va -> true
    backend_unix_x86_64.va -> false
    backend_unix.va -> true
    backend_unix_x86_64.va -> true
    backend_unix.va -> false
    backend_unix_x86_64.va -> false
    backend_unix.va -> false
    backend_unix_x86_64.va -> false |}]

let%expect_test "generic stems containing platform words" =
  List.iter
    (fun t ->
      let path = "linux_tools.va" in
      print_endline (accept t path))
    [ linux_x86_64; windows_x86_64 ];
  [%expect {|
    linux_tools.va -> true
    linux_tools.va -> true |}]

let%expect_test "filter preserves order" =
  let paths =
    [
      "z.va";
      "a_linux.va";
      "b_windows.va";
      "c_unix.va";
      "d_linux_x86_64.va";
      "e_x86_64.va";
    ]
  in
  List.iter
    (fun t -> print_endline (String.concat " " (Discovery.filter t paths)))
    [ linux_x86_64; windows_x86_64; macos_aarch64 ];
  [%expect
    {|
    z.va a_linux.va c_unix.va d_linux_x86_64.va e_x86_64.va
    z.va b_windows.va e_x86_64.va
    z.va c_unix.va |}]

let%expect_test "classify generic, targeted, near miss" =
  let show path =
    match Discovery.classify linux_x86_64 path with
    | Discovery.Generic -> path ^ " generic"
    | Discovery.Targeted { stem; selected } ->
        Printf.sprintf "%s targeted stem=%s selected=%b" path stem selected
    | Discovery.Near_miss { stem; suggestion } ->
        Printf.sprintf "%s near-miss stem=%s suggestion=%s" path stem suggestion
    | Discovery.Not_va -> path ^ " not-va"
  in
  List.iter
    (fun p -> print_endline (show p))
    [
      "platform.va";
      "platform_linux.va";
      "platform_windows_x86_64.va";
      "platform_unix_aarch64.va";
      "platform_linxu.va";
      "platform_unxi.va";
      "linux_tools.va";
      "notes.txt";
    ];
  [%expect
    {|
    platform.va generic
    platform_linux.va targeted stem=platform selected=true
    platform_windows_x86_64.va targeted stem=platform selected=false
    platform_unix_aarch64.va targeted stem=platform selected=false
    platform_linxu.va near-miss stem=platform suggestion=platform_linux.va
    platform_unxi.va near-miss stem=platform suggestion=platform_unix.va
    linux_tools.va generic
    notes.txt not-va |}]
