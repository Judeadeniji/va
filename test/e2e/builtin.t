Builtin target facts: dump without an entry, print fields at runtime,
mode diagnostic, exhaustive switch, and no libc by default on Linux.

  $ ../../src/main.exe dump --builtin
  os: linux
  arch: x86_64
  abi: none
  endian: little
  ptr_bits: 64
  simd_bits: 128
  cpu_has_fma: false
  cpu_has_fp_round: false
  optimize: debug
  compiler_version: 0.1.0
  target_name: x86_64-linux-none
  $ ../../src/main.exe dump --builtin --target x86_64-linux-gnu --mode release-fast
  os: linux
  arch: x86_64
  abi: gnu
  endian: little
  ptr_bits: 64
  simd_bits: 128
  cpu_has_fma: false
  cpu_has_fp_round: false
  optimize: release_fast
  compiler_version: 0.1.0
  target_name: x86_64-linux-gnu
  $ ../../src/main.exe dump --builtin --target wasm32-wasi | grep -E '^(os|abi|ptr_bits|simd_bits|target_name):'
  os: wasi
  abi: none
  ptr_bits: 32
  simd_bits: 0
  target_name: wasm32-wasi-none
  $ ../../src/main.exe dump --builtin --mir; echo "exit=$?"
  error: choose only one of --mir, --llvm, --asm, or --builtin for `va dump`
  Try `va help` for the list of commands.
  exit=2
  $ ../../src/main.exe targets | head -3
  x86_64-linux-none (abi: none, optimize: debug)
  x86_64-linux-gnu (abi: gnu, optimize: debug)
  x86_64-linux-musl (abi: musl, optimize: debug)
  $ ../../src/main.exe env --target x86_64-windows | grep -E '^(target|abi|optimize):'
  target: x86_64-windows-none
  abi: none (from OS default)
  optimize: debug
  $ cat > facts.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const builtin = @import("builtin")
  > fn os_name(os: builtin.Os): str {
  >     return switch os {
  >         case Os.linux { "linux" }
  >         case Os.macos { "macos" }
  >         case Os.windows { "windows" }
  >         case Os.freebsd { "freebsd" }
  >         case Os.wasi { "wasi" }
  >         case Os.freestanding { "freestanding" }
  >     }
  > }
  > fn main(): void | io.IoError {
  >     fmt.println("{} {} {} {} {} {}", [os_name(builtin.os), builtin.ptr_bits, builtin.compiler_version, builtin.target_name, builtin.os.is_unix(), builtin.abi == .none])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe build facts.va -o facts && ./facts
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> facts.va:16:5
     |
  16 |     return
     |     ^^^^^^
  linux 64 0.1.0 x86_64-linux-none true true
  $ readelf -d facts 2>&1 | grep -c NEEDED || true
  0
  $ cat > mode.va <<'EOF'
  > const builtin = @import("builtin")
  > fn main(): i32 {
  >     const m = builtin.mode
  >     return 0
  > }
  > EOF
  $ ../../src/main.exe check mode.va >mode.out 2>&1; echo "exit=$?"; head -1 mode.out
  exit=1
  error[E0202]: `builtin.mode` does not exist. Use `builtin.optimize`, which is one of `builtin.Optimize.debug`, `release_safe`, `release_fast`, or `release_small`. The `--mode` command line flag keeps its name

M2 pruning: mixed conditions, checked dead branches, top-level if.

  $ cat > mixed.va <<'EOF'
  > const builtin = @import("builtin")
  > const TRACE: bool = false
  > fn f(): i32 {
  >     if TRACE && builtin.os == builtin.Os.linux {
  >         return missing_linux_only()
  >     } else {
  >         return 0
  >     }
  > }
  > fn main(): i32 { return f() }
  > EOF
  $ ../../src/main.exe check --target x86_64-windows mixed.va >mixed.out 2>&1; echo "windows exit=$?"
  windows exit=0
  $ ../../src/main.exe check --target x86_64-linux mixed.va >mixed.out 2>&1; echo "linux exit=$?"; head -1 mixed.out
  linux exit=1
  error[E0200]: `missing_linux_only` is not defined here. Check the spelling, or declare it before this point
  $ cat > checked.va <<'EOF'
  > const builtin = @import("builtin")
  > const TRACE: bool = false
  > fn f(): i32 {
  >     if TRACE {
  >         return missing_flag_branch()
  >     } else if builtin.optimize == builtin.Optimize.release_fast {
  >         return missing_release_branch()
  >     } else {
  >         return 0
  >     }
  > }
  > fn main(): i32 { return f() }
  > EOF
  $ ../../src/main.exe check checked.va >checked.out 2>&1; echo "exit=$?"; grep -c "is not defined" checked.out
  exit=1
  2
  $ mkdir -p pkg
  $ cat > pkg/linux_impl.va <<'EOF'
  > pub fn value(): i32 { return 42 }
  > EOF
  $ cat > pkg/main.va <<'EOF'
  > const builtin = @import("builtin")
  > if builtin.os == builtin.Os.linux {
  >     const impl = @import("./linux_impl.va")
  >     type Handle = i32
  >     extern "c" fn puts(s: [*:0]u8): i32
  > } else {
  >     const impl = @import("./windows_impl.va")
  >     type Handle = i64
  >     extern "c" fn win_puts(s: [*:0]u8): i32
  > }
  > fn main(): i32 {
  >     const h: Handle = 0
  >     _ = h
  >     return impl.value() - 42
  > }
  > EOF
  $ ../../src/main.exe run pkg/main.va; echo "linux run exit=$?"
  linux run exit=0
  $ ../../src/main.exe check --target x86_64-windows pkg/main.va >pkg.out 2>&1; echo "windows exit=$?"; head -1 pkg.out
  windows exit=1
  error[E0202]: unknown import "./windows_impl.va" from pkg/main.va: no such file, manifest dependency, [alias] target, or stdlib package. Check the path, or declare it in va.toml

A non-declaration statement in a top-level `if` is an error in the
taken branch, skipped in a target-proven dead branch, and still an
error in a constant-dead branch:

  $ cat > topstmt.va <<'EOF'
  > const builtin = @import("builtin")
  > if builtin.os == builtin.Os.linux {
  >     missing_symbol_xyz
  > }
  > fn main(): i32 { return 42 }
  > EOF
  $ ../../src/main.exe check --target x86_64-linux topstmt.va >topstmt.out 2>&1; echo "linux exit=$?"; head -1 topstmt.out
  linux exit=1
  error[E0315]: only declarations may appear inside a top-level `if`: a function, type, constant, or import. Move this statement into a function
  $ ../../src/main.exe check --target x86_64-windows topstmt.va; echo "windows exit=$?"
  windows exit=0
  $ cat > topstmt_else.va <<'EOF'
  > const builtin = @import("builtin")
  > if builtin.os == builtin.Os.windows {
  >     fn answer(): i32 { return 1 }
  > } else {
  >     missing_symbol_xyz()
  > }
  > fn main(): i32 { return 42 }
  > EOF
  $ ../../src/main.exe check --target x86_64-linux topstmt_else.va >topstmt.out 2>&1; echo "linux exit=$?"; head -1 topstmt.out
  linux exit=1
  error[E0315]: only declarations may appear inside a top-level `if`: a function, type, constant, or import. Move this statement into a function
  $ ../../src/main.exe check --target x86_64-windows topstmt_else.va; echo "windows exit=$?"
  windows exit=0
  $ cat > topstmt_const.va <<'EOF'
  > comptime const flag: bool = false
  > if flag {
  >     missing_symbol_xyz
  > }
  > fn main(): i32 { return 42 }
  > EOF
  $ ../../src/main.exe check topstmt_const.va >topstmt.out 2>&1; echo "const exit=$?"; head -1 topstmt.out
  const exit=1
  error[E0315]: only declarations may appear inside a top-level `if`: a function, type, constant, or import. Move this statement into a function

Freestanding rejects hosted imports and hosted members, naming them;
pure code builds, exits with main's status, and links no hosted
runtime implementation:

  $ cat > fs_os.va <<'EOF'
  > const os = @import("os")
  > fn main(): i32 { return i32(os.pid()) }
  > EOF
  $ ../../src/main.exe check --freestanding fs_os.va >fs.out 2>&1; echo "exit=$?"; head -1 fs.out
  exit=1
  error[E0513]: import "os" needs a hosted runtime, so it cannot be used in a freestanding build. Remove the import, or drop `--freestanding`
  $ cat > fs_fmt.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > fn main(): void | io.IoError {
  >     fmt.println("hi")?
  >     return
  > }
  > EOF
  $ ../../src/main.exe check --freestanding fs_fmt.va >fs2.out 2>&1; echo "exit=$?"; head -1 fs2.out
  exit=1
  error[E0513]: `fmt.println` needs a hosted runtime, so it cannot be used in a freestanding build. Drop `--freestanding`, or move this behind your platform layer
  $ cat > fs_time.va <<'EOF'
  > const time = @import("time")
  > fn main(): i32 { return i32(time.now_wall().nanos()) }
  > EOF
  $ ../../src/main.exe check --freestanding fs_time.va >fs3.out 2>&1; echo "exit=$?"; head -1 fs3.out
  exit=1
  error[E0513]: `time.now_wall` needs a hosted runtime, so it cannot be used in a freestanding build. Drop `--freestanding`, or move this behind your platform layer
  $ cat > fs_pure.va <<'EOF'
  > fn main(): i32 { return 42 }
  > EOF
  $ ../../src/main.exe build --target x86_64-freestanding-none fs_pure.va -o fs_pure && ./fs_pure; echo "freestanding run exit=$?"
  freestanding run exit=42
  $ ../../src/main.exe build --freestanding fs_pure.va -o fs_pure2 && ./fs_pure2; echo "flag run exit=$?"
  flag run exit=42

Compiler-generated only: there is no stdlib/builtin folder, the
surface below comes from the compiler, and a stray builtin folder
in a stdlib tree is ignored rather than loaded.

  $ cat > decl.va <<'EOF'
  > const builtin = @import("builtin")
  > fn main(): i32 {
  >     const a: i32 = switch builtin.arch {
  >         case Arch.x86_64 { 1 }
  >         case Arch.aarch64 { 2 }
  >         case Arch.riscv64 { 3 }
  >         case Arch.x86 { 4 }
  >         case Arch.arm { 5 }
  >         case Arch.wasm32 { 6 }
  >     }
  >     const b: i32 = switch builtin.abi {
  >         case Abi.gnu { 1 }
  >         case Abi.musl { 2 }
  >         case Abi.msvc { 3 }
  >         case Abi.none { 4 }
  >     }
  >     const c: i32 = switch builtin.endian {
  >         case Endian.little { 1 }
  >         case Endian.big { 2 }
  >     }
  >     const d: i32 = switch builtin.optimize {
  >         case Optimize.debug { 1 }
  >         case Optimize.release_safe { 2 }
  >         case Optimize.release_fast { 3 }
  >         case Optimize.release_small { 4 }
  >     }
  >     return a * 1000 + b * 100 + c * 10 + d
  > }
  > EOF
  $ ../../src/main.exe build decl.va -o decl && ./decl; echo "exit=$?"
  exit=131
  $ STD=$(dirname $(readlink -f ../../src/main.exe))/../../../stdlib
  $ test -e $STD/builtin && echo present || echo "no builtin folder"
  no builtin folder
  $ ../../src/main.exe dump --builtin | cut -d: -f1 | tr '\n' ' '; echo
  os arch abi endian ptr_bits simd_bits cpu_has_fma cpu_has_fp_round optimize compiler_version target_name 
  $ ../../src/main.exe dump --builtin --target x86_64-windows-none | head -1
  os: windows
  $ mkdir -p fakestd/builtin
  $ cp -r $STD/mem fakestd/mem
  $ printf 'pub const os: i32 = 999\nthis is not va source\n' > fakestd/builtin/index.va
  $ VA_STDLIB_DIR=$PWD/fakestd ../../src/main.exe check decl.va; echo "check exit=$?"
  check exit=0
  $ VA_STDLIB_DIR=$PWD/fakestd ../../src/main.exe dump --builtin | head -1
  os: linux

No prelude: package names resolve only through an import alias.
Unimported fmt/io are plain unknown names suggesting the import,
and importing under another name does not unlock the bare name.

  $ cat > noimport.va <<'EOF'
  > const builtin = @import("builtin")
  > fn main(): void | io.IoError {
  >     fmt.println("os={}", [builtin.os])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe check noimport.va >noimport.out 2>&1; echo "exit=$?"; grep -o '`[a-z]*` is not defined here. Import it first: `const [a-z]* = @import("[a-z]*")`' noimport.out
  exit=1
  `io` is not defined here. Import it first: `const io = @import("io")`
  `fmt` is not defined here. Import it first: `const fmt = @import("fmt")`
  $ cat > alias.va <<'EOF'
  > const f = @import("fmt")
  > const i = @import("io")
  > fn main(): void | i.IoError {
  >     f.println("alias ok")?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run alias.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
    --> alias.va:5:5
    |
  5 |     return
    |     ^^^^^^
  alias ok

Enum formatting: {} prints the backing integer; @variant_of prints
the variant name, for builtin enums, payload enums, and error
enums alike.

  $ cat > nameof.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const builtin = @import("builtin")
  > enum Color { Red Green }
  > enum Shape { Circle(radius: f64) Empty }
  > enum(error) Problem { Missing, Broken }
  > comptime const green: str = @variant_of(Color.Green)
  > fn main(): void | io.IoError {
  >     fmt.println("os={} name={} abi={}", [builtin.os, @variant_of(builtin.os), @variant_of(builtin.abi)])?
  >     fmt.println("{} {} {} {}", [Color.Green, green, @variant_of(Shape.Circle(1.5)), @variant_of(Problem.Missing)])?
  >     return
  > }
  > EOF
  $ ../../src/main.exe run nameof.va
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> nameof.va:11:5
     |
  11 |     return
     |     ^^^^^^
  os=0 name=linux abi=none
  1 Green Circle Missing
