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
    (fn platform (): i32 (block: void (return (: (block: i32 (assign = _ (: (binary == (: (name builtin.os) builtin.Os) (: (dot linux) builtin.Os)) bool)) (: (block: i32 (: (literal 1) i32)) i32)) i32))))
    (fn unix (): i32 (block: void (return (: (block: i32 (assign = _ (: (method-call (: (field (: (name builtin.os) builtin.Os) is_unix) (fn (): bool)) (: (name builtin.os) builtin.Os)) bool)) (: (block: i32 (: (literal 2) i32)) i32)) i32)))))
    windows target, windows source:
    (module main
    (const builtin: (module builtin) = (: (intrinsic @import (: (literal "builtin") str)) (module builtin)))
    (fn platform (): i32 (block: void (return (: (block: i32 (assign = _ (: (binary == (: (name builtin.os) builtin.Os) (: (dot windows) builtin.Os)) bool)) (: (block: i32 (: (literal 3) i32)) i32)) i32)))))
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
    (fn switched (): i32 (block: void (return (: (block: i32 (assign = _ (: (name builtin.os) builtin.Os)) (: (block: i32 (: (literal 10) i32)) i32)) i32))))
    (fn platform (): i32 (block: void (return (: (name PLATFORM) i32))))
    (fn bits (): i32 (block: void (return (: (block: i32 (assign = _ (: (binary == (: (name builtin.ptr_bits) u8) (: (literal 64) u8)) bool)) (: (block: i32 (: (literal 64) i32)) i32)) i32)))))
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

let%expect_test "abi prunes unchecked, optimize is checked, mode is gone" =
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
fn abi(): i32 {
    return if builtin.abi == .none { 1 } else { missing_libc_value() }
}
fn opt(): i32 {
    return if builtin.optimize == builtin.Optimize.debug { 2 } else { missing_release_value() }
}
fn wasi(): i32 {
    return if builtin.os == .wasi { missing_wasi_value() } else { 3 }
}
|};
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
fn f(): i32 {
    const m = builtin.mode
    return 0
}
|};
  [%expect
    {|
    E0200: `missing_release_value` is not defined here. Check the spelling, or declare it before this point
    E0202: `builtin.mode` does not exist. Use `builtin.optimize`, which is one of `builtin.Optimize.debug`, `release_safe`, `release_fast`, or `release_small`. The `--mode` command line flag keeps its name
    |}]

let%expect_test "misspelled builtin variant errors instead of pruning" =
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
fn f(): i32 {
    return if builtin.os == builtin.Os.linx { 1 } else { 0 }
}
|};
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
fn f(os: builtin.Os): i32 {
    return switch os {
        case Os.linux { 1 }
        case Os.macos { 2 }
        case Os.windows { 3 }
        case Os.freebsd { 4 }
        case Os.wasi { 5 }
        case Os.freestanding { 6 }
    }
}
fn g(abi: builtin.Abi): i32 {
    return switch abi {
        case Abi.gnu { 1 }
    }
}
|};
  [%expect
    {|
    E0203: `linx` is not a variant of builtin.Os. The variants are: linux, macos, windows, freebsd, wasi, freestanding
    E0316: non-exhaustive switch over builtin.Abi: missing musl, msvc, none. Add a case for each missing variant, or an else arm
    |}]

let%expect_test "builtin facts materialize as MIR constants" =
  Test_harness.print_mir
    {|const builtin = @import("builtin")
fn bits(): u8 { return builtin.ptr_bits }
fn target(): str { return builtin.target_name }
fn unix(): bool { return builtin.os.is_unix() }
|};
  [%expect
    {|
    global builtin: (module builtin)

    fn init.builtin(): (module builtin) {
    bb0 entry:
      %v0: str = const "builtin"
      %v1: (module builtin) = intrinsic @import(%v0)
      return %v1
    }

    fn bits(): u8 {
    bb0 entry:
      %v0: u8 = const 64
      return %v0
    }

    fn target(): str {
    bb0 entry:
      %v0: str = const "x86_64-linux-none"
      return %v0
    }

    fn unix(): bool {
    bb0 entry:
      %v0: bool = const true
      return %v0
    }
    |}]

let mixed_source =
  {|const builtin = @import("builtin")
const TRACE: bool = false
fn f(): i32 {
    if TRACE && builtin.os == builtin.Os.linux {
        return missing_linux_only()
    } else {
        return 0
    }
}
|}

let%expect_test "mixed condition: skipped on windows, checked on linux" =
  print_endline "windows:";
  Test_harness.print_hir_errors ~target:Test_harness.windows_target mixed_source;
  print_endline "linux:";
  Test_harness.print_hir_errors mixed_source;
  [%expect
    {|
    windows:
    ok
    linux:
    E0200: `missing_linux_only` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "constant flag and optimize branches are checked" =
  Test_harness.print_hir_errors
    {|const TRACE: bool = false
fn f(): i32 {
    if TRACE {
        return missing_flag_branch()
    } else {
        return 0
    }
}
|};
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
fn f(): i32 {
    if builtin.optimize == builtin.Optimize.release_fast {
        return missing_release_branch()
    } else {
        return 0
    }
}
|};
  [%expect
    {|
    E0200: `missing_flag_branch` is not defined here. Check the spelling, or declare it before this point
    E0200: `missing_release_branch` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "else-if chains prune per target fact" =
  let source =
    {|const builtin = @import("builtin")
fn f(): i32 {
    if builtin.os == builtin.Os.linux {
        return 1
    } else if builtin.os == builtin.Os.windows {
        return missing_windows_branch()
    } else {
        return missing_other_branch()
    }
}
|}
  in
  print_endline "linux:";
  Test_harness.print_hir_errors source;
  print_endline "windows:";
  Test_harness.print_hir_errors ~target:Test_harness.windows_target source;
  [%expect
    {|
    linux:
    ok
    windows:
    E0200: `missing_windows_branch` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "switch: target arms skipped, optimize arms checked" =
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
fn f(): i32 {
    return switch builtin.os {
        case Os.linux { 1 }
        case Os.windows { missing_windows_arm() }
        else { 3 }
    }
}
|};
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
fn f(): i32 {
    return switch builtin.optimize {
        case Optimize.debug { 1 }
        case Optimize.release_fast { missing_release_arm() }
        else { 3 }
    }
}
|};
  [%expect
    {|
    ok
    E0200: `missing_release_arm` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "aliases and helpers carry target facts" =
  let source =
    {|const builtin = @import("builtin")
const os = builtin.os
fn is_linux(): bool { return builtin.os == builtin.Os.linux }
fn is_unix_os(os: builtin.Os): bool {
    return os == builtin.Os.linux || os == builtin.Os.macos
}
fn f(): i32 {
    if is_linux() {
        return 1
    } else if is_unix_os(os) {
        return missing_unix_branch()
    } else {
        return missing_other_branch()
    }
}
|}
  in
  print_endline "linux:";
  Test_harness.print_hir_errors source;
  print_endline "windows:";
  Test_harness.print_hir_errors ~target:Test_harness.windows_target source;
  [%expect
    {|
    linux:
    ok
    windows:
    E0200: `missing_other_branch` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "top-level if selects declarations per target" =
  let source =
    {|const builtin = @import("builtin")
if builtin.os == builtin.Os.linux {
    const PLATFORM: i32 = 1
    type Handle = i32
    extern "c" fn linux_puts(s: [*:0]u8): i32
} else {
    const PLATFORM: i32 = missing_windows_value()
    type Handle = i64
    extern "c" fn windows_puts(s: [*:0]u8): i32
}
fn f(): i32 {
    const h: Handle = 0
    _ = h
    return PLATFORM
}
|}
  in
  print_endline "linux:";
  Test_harness.print_hir_errors source;
  print_endline "windows:";
  Test_harness.print_hir_errors ~target:Test_harness.windows_target source;
  [%expect
    {|
    linux:
    ok
    windows:
    E0200: `missing_windows_value` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "top-level constant flag dead branch is checked" =
  Test_harness.print_hir_errors
    {|const FLAG: bool = false
if FLAG {
    const X: i32 = missing_dead_value()
} else {
    const X: i32 = 1
}
fn f(): i32 { return X }
|};
  Test_harness.print_hir_errors
    {|const builtin = @import("builtin")
if builtin.optimize == builtin.Optimize.debug {
    const X: i32 = 1
} else {
    const X: i32 = missing_release_value()
}
fn f(): i32 { return X }
|};
  [%expect
    {|
    E0200: `missing_dead_value` is not defined here. Check the spelling, or declare it before this point
    E0200: `missing_release_value` is not defined here. Check the spelling, or declare it before this point
    |}]

let%expect_test "dead branches are removed from MIR" =
  Test_harness.print_mir
    {|const TRACE: bool = false
fn f(): i32 {
    if TRACE {
        return 99
    } else {
        return 0
    }
}
|};
  [%expect
    {|
    global TRACE: bool

    fn init.TRACE(): bool {
    bb0 entry:
      %v0: bool = const false
      return %v0
    }

    fn f(): i32 {
    bb0 entry:
      %v0: *bool = global_ref TRACE
      %v1: bool = load_ptr %v0
      %v2: i32 = const 0
      return %v2
    bb1 dead:
      %v4: void = convert %v3 to void
      %v5: i32 = convert %v4 to i32
      return %v5
    }
    |}]

let%expect_test "checked-dead block builds on its own declarations" =
  Test_harness.print_hir_errors
    {|struct Point { pub x: i32 }
fn make(): Point { return Point { x: 1 } }
const FLAG: bool = false
if FLAG {
    struct Point { pub x: i32, pub y: i32 }
    fn make(): Point { return Point { x: 1, y: 2 } }
    fn total(p: Point): i32 { return p.x + p.y }
    fn use_it() { return total(make()) }
    enum Color { Red, Green }
    fn pick(): Color { return Color.Red }
    type Alias = Point
    fn via_alias(a: Alias): i32 { return total(a) }
    comptime const N = 3
    fn arr(): [N]i32 { return [1, 2, 3] }
    const answer: i32 = 42
    fn get_answer(): i32 { return answer }
}
fn f(): i32 { return make().x }
|};
  [%expect {| ok |}]

let%expect_test "checked-dead declarations do not leak or hide errors" =
  Test_harness.print_hir_errors
    {|const FLAG: bool = false
if FLAG {
    struct Point { pub x: i32 }
    fn bad(p: Point): i32 { return p.y }
    fn hidden(): i32 { return 1 }
}
fn f(): i32 { return hidden() }
|};
  [%expect
    {|
    E0203: type Point has no field `y`
    E0200: `hidden` is not defined here. Check the spelling, or declare it before this point
    |}]
