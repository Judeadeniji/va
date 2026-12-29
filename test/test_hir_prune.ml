let linux_source =
  {|const builtin = @import("builtin")
fn platform(): i32 {
    return if builtin.os == .linux { 1 } else { missing_windows_syscall() }
}
fn unix(): i32 {
    return if builtin.os.is_unix() { 2 } else { missing_non_unix_syscall() }
}
|}

let windows_source =
  {|const builtin = @import("builtin")
fn platform(): i32 {
    return if builtin.os == .windows { 3 } else { missing_linux_syscall() }
}
|}

let%expect_test "dead platform branches are not resolved" =
  print_endline "linux target, linux source:";
  Test_harness.print_hir ~target:Test_harness.default_target linux_source;
  print_endline "windows target, windows source:";
  Test_harness.print_hir ~target:Test_harness.windows_target windows_source;
  [%expect
    {|
    linux target, linux source:
    (module main
    (const builtin: (module builtin) = (: (intrinsic @import (: (literal "builtin") str)) (module builtin)))
    (fn platform (): i32 (block: void (return (: (block: i32 (: (literal 1) i32)) i32))))
    (fn unix (): i32 (block: void (return (: (block: i32 (: (literal 2) i32)) i32)))))
    windows target, windows source:
    (module main
    (const builtin: (module builtin) = (: (intrinsic @import (: (literal "builtin") str)) (module builtin)))
    (fn platform (): i32 (block: void (return (: (block: i32 (: (literal 3) i32)) i32)))))
    |}]

let%expect_test "taken platform branches are resolved" =
  print_endline "windows target, linux source:";
  Test_harness.print_hir_errors ~target:Test_harness.windows_target linux_source;
  print_endline "linux target, windows source:";
  Test_harness.print_hir_errors ~target:Test_harness.default_target
    windows_source;
  [%expect
    {|
    windows target, linux source:
    E0200: `missing_windows_syscall` is not defined here. Check the spelling, or declare it before this point
    E0200: `missing_non_unix_syscall` is not defined here. Check the spelling, or declare it before this point
    linux target, windows source:
    E0200: `missing_linux_syscall` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "builtin switch and item pruning" =
  let source =
    {|const builtin = @import("builtin")
comptime if (builtin.os == .linux) {
    const PLATFORM: i32 = 1
} else {
    const PLATFORM: i32 = missing_windows_value()
}
fn switched(): i32 {
    return switch builtin.os {
        case Os.linux { 10 }
        case Os.windows { missing_windows_syscall() }
        else { 30 }
    }
}
fn platform(): i32 { return PLATFORM }
fn bits(): i32 {
    return if builtin.ptr_bits == 64 { 64 } else { missing_32_bit_value() }
}
|}
  in
  print_endline "linux:";
  Test_harness.print_hir ~target:Test_harness.default_target source;
  print_endline "windows errors:";
  Test_harness.print_hir_errors ~target:Test_harness.windows_target source;
  [%expect
    {|
    linux:
    (module main
    (const builtin: (module builtin) = (: (intrinsic @import (: (literal "builtin") str)) (module builtin)))
    (const PLATFORM: i32 = (: (literal 1) i32))
    (fn switched (): i32 (block: void (return (: (block: i32 (: (literal 10) i32)) i32))))
    (fn platform (): i32 (block: void (return (: (name PLATFORM) i32))))
    (fn bits (): i32 (block: void (return (: (block: i32 (: (literal 64) i32)) i32)))))
    windows errors:
    E0200: `missing_windows_value` is not defined here. Check the spelling, or declare it before this point
    E0200: `missing_windows_syscall` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "guarded builtin switch arm is not pruned" =
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
fn switched(flag: bool): i32 {
    return switch builtin.os {
        case Os.linux if flag { 10 }
        case Os.windows { 20 }
        else { 30 }
    }
}
|};
  [%expect {| ok |}]
