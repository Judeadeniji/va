Builtin target facts: dump without an entry, print fields at runtime,
mode diagnostic, exhaustive switch, and no libc by default on Linux.

  $ ../../src/main.exe dump --builtin
  os: linux
  arch: x86_64
  abi: none
  endian: little
  ptr_bits: 64
  optimize: debug
  compiler_version: 0.1.0
  target_name: x86_64-linux-none
  $ ../../src/main.exe dump --builtin --target x86_64-linux-gnu --mode release-fast
  os: linux
  arch: x86_64
  abi: gnu
  endian: little
  ptr_bits: 64
  optimize: release_fast
  compiler_version: 0.1.0
  target_name: x86_64-linux-gnu
  $ ../../src/main.exe dump --builtin --target wasm32-wasi | grep -E '^(os|abi|ptr_bits|target_name):'
  os: wasi
  abi: none
  ptr_bits: 32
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
  target: x86_64-windows-msvc
  abi: msvc
  optimize: debug
  $ cat > facts.va <<'EOF'
  > const fmt = @import("fmt")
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
