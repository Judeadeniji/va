Libc opt-in by ABI, target precedence, dead switch bodies, mixed
conditions, and memory routines that must not self-recurse.

Precedence: manifest default, flag without ABI inherits manifest ABI
on OS match, OS default none on mismatch, explicit ABI wins.

  $ mkdir -p pkg/src
  $ printf '[package]\nname = "pkg"\n\n[targets]\ndefault = "x86_64-linux-gnu"\n' > pkg/va.toml
  $ printf 'fn main(): i32 {\n return 0\n}\n' > pkg/src/main.va
  $ cd pkg && ../../../src/main.exe env | grep -E '^(target|arch|os|abi|linkage|libc):'
  target: x86_64-linux-gnu
  arch: x86_64 (from manifest [targets] default in $TESTCASE_ROOT/pkg/va.toml)
  os: linux (from manifest [targets] default in $TESTCASE_ROOT/pkg/va.toml)
  abi: gnu (from manifest [targets] default in $TESTCASE_ROOT/pkg/va.toml)
  linkage: dynamic glibc (libc opt-in)
  libc: linked (opted in by the gnu ABI; runtime uses libc startup and pthread threading)
  $ ../../../src/main.exe env --target x86_64-linux | grep -E '^(target|abi):'
  target: x86_64-linux-gnu
  abi: gnu (from manifest [targets] default in $TESTCASE_ROOT/pkg/va.toml (flag named no ABI, OS matches))
  $ ../../../src/main.exe env --target x86_64-linux-none | grep -E '^(target|abi|linkage|libc):'
  target: x86_64-linux-none
  abi: none (from --target flag)
  linkage: static, no libc, direct syscalls
  libc: not linked
  $ ../../../src/main.exe env --target x86_64-windows | grep -E '^(target|abi|linkage):'
  target: x86_64-windows-none
  abi: none (from OS default (manifest default is for another OS))
  linkage: dynamic kernel32 only, no CRT
  $ ../../../src/main.exe env --target x86_64-windows-msvc | grep -E '^(target|linkage|note):'
  target: x86_64-windows-msvc
  linkage: dynamic UCRT (CRT opt-in, unverified without a Windows SDK)
  note: msvc/UCRT linking is unverified until tested with a Windows SDK
  $ cd ..
  $ ../../src/main.exe env | grep -E '^(target|abi):'
  target: x86_64-linux-none
  abi: none (from host default (no libc unless opted in))
  $ printf '[package]\nname = "bad"\n\n[targets]\ndefault = "x86_64-linux"\n' > pkg/va.toml
  $ cd pkg && ../../../src/main.exe env 2>&1 | grep -o 'must be a full triple'; cd ..
  must be a full triple

Libc thread: spawned VA thread calls libc through extern, main joins.

  $ cat > thread_libc.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > const thread = @import("thread")
  > extern "c" fn strlen(s: [*:0]u8): usize
  > extern "c" fn puts(s: [*:0]u8): i32
  > fn work(): usize {
  >   var n: usize = 0
  >   unsafe {
  >     n = strlen("hello from thread")
  >     _ = puts("thread puts")
  >   }
  >   return n
  > }
  > fn main(): void | io.IoError {
  >   const h = thread.spawn(work)
  >   const r = h.join()
  >   if @is_error(r) {
  >     fmt.println("panic")?
  >     return
  >   }
  >   fmt.println("len={}", [r])?
  >   return
  > }
  > EOF
  $ ../../src/main.exe run --target x86_64-linux-gnu thread_libc.va | sort
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> thread_libc.va:22:3
     |
  22 |   return
     |   ^^^^^^
  len=17
  thread puts
  $ readelf -d thread_libc | grep -o 'libc.so.6' | head -1
  libc.so.6
  $ ../../src/main.exe run --target x86_64-linux-gnu --static thread_libc.va | sort
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> thread_libc.va:22:3
     |
  22 |   return
     |   ^^^^^^
  len=17
  thread puts
  $ readelf -d thread_libc 2>&1 | grep -c NEEDED || true
  0
  $ VA_SYSROOT=/nonexistent ../../src/main.exe build --target x86_64-linux-musl thread_libc.va 2>&1 | grep -o 'opts into musl libc, but [^,]*'
  opts into musl libc, but the C startup file crt1.o was not found
  $ ../../src/main.exe build -lc thread_libc.va 2>&1 | grep -o '\-lc asks to link libc, but target [^,]*'
  -lc asks to link libc, but target x86_64-linux-none has ABI none

Memory routines: large copies and fills in every optimize mode, no
self-call in IR or asm (nobuiltin stops loop-idiom recognition).

  $ cat > mem.va <<'EOF'
  > const fmt = @import("fmt")
  > const io = @import("io")
  > extern "c" fn memcpy(dst: *u8, src: *u8, n: usize): *u8
  > extern "c" fn memmove(dst: *u8, src: *u8, n: usize): *u8
  > extern "c" fn memset(dst: *u8, v: i32, n: usize): *u8
  > extern "c" fn memcmp(a: *u8, b: *u8, n: usize): i32
  > fn main(): void | io.IoError {
  >   var src: [8192]u8
  >   var dst: [8192]u8
  >   var i: usize = 0
  >   while i < 8192 {
  >     src[i] = 65
  >     i = i + 1
  >   }
  >   unsafe {
  >     _ = memcpy(&dst[0], &src[0], 8192)
  >     _ = memset(&dst[0], 66, 4096)
  >     _ = memmove(&dst[1], &dst[0], 8191)
  >   }
  >   var cmp: i32 = 0
  >   unsafe {
  >     cmp = memcmp(&dst[0], &dst[1], 4095)
  >   }
  >   fmt.println("{} {} {} {}", [dst[0], dst[4096], dst[8191], cmp])?
  >   return
  > }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe run --mode $mode mem.va; ../../src/main.exe dump --llvm --mode $mode mem.va > mem.ll; grep -c 'nobuiltin' mem.ll; ../../src/main.exe dump --asm --mode $mode mem.va > mem.s; awk '/^(memcpy|memmove|memset|memcmp):/{f=substr($0,1,length($0)-1)} /^[a-zA-Z_][a-zA-Z0-9_.]*:/{if($0 !~ /^(memcpy|memmove|memset|memcmp):/) f=""} f != "" && $0 ~ ("call[[:space:]]+" f "([[:space:]]|$)"){print "self-call in", f}' mem.s; echo "$mode ok"; done
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  66 66 65 0
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  11
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  debug ok
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  66 66 65 0
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  11
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  release-safe ok
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  66 66 65 0
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  11
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  release-fast ok
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  66 66 65 0
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  11
  warning[W0023]: this type annotation only repeats what the initializer already says; remove it
     --> mem.va:20:12
     |
  20 |   var cmp: i32 = 0
     |            ^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> mem.va:25:3
     |
  25 |   return
     |   ^^^^^^
  release-small ok

Dead switch bodies emit no code in any optimize mode, guarded or not.

  $ cat > sw.va <<'EOF'
  > const builtin = @import("builtin")
  > fn main(): i32 {
  >   return switch builtin.os {
  >     case Os.linux if true { 1}
  >     case Os.windows { 22222}
  >     case Os.macos { 33333}
  >     else { 7}
  >   }
  > }
  > EOF
  $ for mode in debug release-safe release-fast release-small; do ../../src/main.exe build --mode $mode sw.va -o swbin && ./swbin; echo "$mode exit=$?"; ../../src/main.exe dump --llvm --mode $mode sw.va | grep -c '22222\|33333' || true; ../../src/main.exe dump --mir --mode $mode sw.va | grep -c '22222\|33333' || true; done
  debug exit=1
  0
  0
  release-safe exit=1
  0
  0
  release-fast exit=1
  0
  0
  release-small exit=1
  0
  0

Mixed conditions: non-target facts are unknown. Target alone proving
the branch decides skipping, including else and negation.

  $ cat > mix.va <<'EOF'
  > const builtin = @import("builtin")
  > comptime const TRACE = false
  > fn main(): i32 {
  >   if TRACE || builtin.os == builtin.Os.linux {
  >     return 1
  >   } else {
  >     return missing_symbol_xyz
  >   }
  > }
  > EOF
  $ ../../src/main.exe run mix.va; echo "linux exit=$?"
  warning[W0020]: the branch above always leaves, so this `else` is not needed; move its code after the `if` and drop the `else`
    --> mix.va:6:10
    |
  6 |   } else {
    |          ^
  linux exit=1
  $ ../../src/main.exe check --target x86_64-windows-none mix.va 2>&1 | grep -c missing_symbol_xyz
  2
  $ cat > mix2.va <<'EOF'
  > const builtin = @import("builtin")
  > comptime const TRACE = true
  > fn main(): i32 {
  >   if !TRACE && builtin.os == builtin.Os.windows {
  >     return missing_symbol_xyz
  >   } else {
  >     return 3
  >   }
  > }
  > EOF
  $ ../../src/main.exe run mix2.va; echo "linux exit=$?"
  warning[W0020]: the branch above always leaves, so this `else` is not needed; move its code after the `if` and drop the `else`
    --> mix2.va:6:10
    |
  6 |   } else {
    |          ^
  linux exit=3
  $ ../../src/main.exe check --target x86_64-windows-none mix2.va 2>&1 | grep -c missing_symbol_xyz
  2
  $ cat > mix3.va <<'EOF'
  > const builtin = @import("builtin")
  > comptime const TRACE = false
  > fn main(): i32 {
  >   if TRACE || builtin.os == builtin.Os.windows {
  >     return missing_symbol_xyz
  >   } else {
  >     return 4
  >   }
  > }
  > EOF
  $ ../../src/main.exe check mix3.va 2>&1 | grep -c missing_symbol_xyz
  2
