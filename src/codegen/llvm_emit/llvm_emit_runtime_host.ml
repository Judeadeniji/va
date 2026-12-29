(* Hosted runtime helpers for stdlib fs/os/process/thread/time packages.
   Semantic helpers over raw syscalls, no libc. Linux x86_64 and
   aarch64 are implemented; other targets return -38 (ENOSYS) from
   syscall-backed helpers, while args/env/exit/clock helpers that only
   read runtime state still work where the state exists. *)
open Va_base

type numbers = {
  openat : int;
  close : int;
  read : int;
  lseek : int;
  unlinkat : int;
  mkdirat : int;
  renameat : int;
  fstat : int;
  clock_gettime : int;
  nanosleep : int;
  sched_yield : int;
  getpid : int;
  gettid : int;
  fork : int;
  execve : int;
  wait4 : int;
  kill : int;
  getcwd : int;
  faccessat : int;
  sched_getaffinity : int;
  mmap : int;
  munmap : int;
  mremap : int;
}

let numbers (t : Target.t) =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      Some
        {
          openat = 257;
          close = 3;
          read = 0;
          lseek = 8;
          unlinkat = 263;
          mkdirat = 258;
          renameat = 264;
          fstat = 5;
          clock_gettime = 228;
          nanosleep = 35;
          sched_yield = 24;
          getpid = 39;
          gettid = 186;
          fork = 57;
          execve = 59;
          wait4 = 61;
          kill = 62;
          getcwd = 79;
          faccessat = 269;
          sched_getaffinity = 204;
          mmap = 9;
          munmap = 11;
          mremap = 25;
        }
  | Target.Aarch64, Target.Linux ->
      Some
        {
          openat = 56;
          close = 57;
          read = 63;
          lseek = 62;
          unlinkat = 35;
          mkdirat = 34;
          renameat = 38;
          fstat = 80;
          clock_gettime = 113;
          nanosleep = 101;
          sched_yield = 124;
          getpid = 172;
          gettid = 178;
          fork = -1;
          execve = 221;
          wait4 = 260;
          kill = 129;
          getcwd = 17;
          faccessat = 48;
          sched_getaffinity = 122;
          mmap = 222;
          munmap = 215;
          mremap = 216;
        }
  | _ -> None

let syscall6 (t : Target.t) =
  match (t.arch, t.os) with
  | Target.X86_64, Target.Linux ->
      {|
define i64 @__va_host_sys6(i64 %nr, i64 %a, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f) {
entry:
  %r = call i64 asm sideeffect "syscall", "={rax},{rax},{rdi},{rsi},{rdx},{r10},{r8},{r9},~{rcx},~{r11},~{memory}"(i64 %nr, i64 %a, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f)
  ret i64 %r
}
|}
  | Target.Aarch64, Target.Linux ->
      {|
define i64 @__va_host_sys6(i64 %nr, i64 %a, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f) {
entry:
  %r = call i64 asm sideeffect "svc #0", "={x0},{x8},{x0},{x1},{x2},{x3},{x4},{x5},~{memory}"(i64 %nr, i64 %a, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f)
  ret i64 %r
}
|}
  | _ ->
      {|
define i64 @__va_host_sys6(i64 %nr, i64 %a, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f) {
entry:
  ret i64 -38
}
|}

let emit (t : Target.t) =
  let bits = t.ptr_bits in
  let n = numbers t in
  let nr f = match n with Some x -> f x | None -> -1 in
  syscall6 t
  ^ Printf.sprintf
      {|
define i64 @__va_host_strlen(ptr %%p) {
entry:
  %%isnull = icmp eq ptr %%p, null
  br i1 %%isnull, label %%zero, label %%loop
zero:
  ret i64 0
loop:
  %%i = phi i64 [0, %%entry], [%%next, %%body]
  %%slot = getelementptr i8, ptr %%p, i64 %%i
  %%c = load i8, ptr %%slot
  %%done = icmp eq i8 %%c, 0
  br i1 %%done, label %%out, label %%body
body:
  %%next = add i64 %%i, 1
  br label %%loop
out:
  ret i64 %%i
}

define ptr @__va_host_copy_cstr(ptr %%buf, ptr %%p, i64 %%len) {
entry:
  call void @llvm.memcpy.p0.p0.i64(ptr %%buf, ptr %%p, i64 %%len, i1 false)
  %%end = getelementptr i8, ptr %%buf, i64 %%len
  store i8 0, ptr %%end
  ret ptr %%buf
}

define i64 @__va_host_open(ptr %%path, i64 %%len, i64 %%flags, i64 %%mode) {
entry:
  %%cpath_size = add i64 %%len, 1
  %%cpath_buf = alloca i8, i64 %%cpath_size
  %%cpath = call ptr @__va_host_copy_cstr(ptr %%cpath_buf, ptr %%path, i64 %%len)
  %%path_i = ptrtoint ptr %%cpath to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 -100, i64 %%path_i, i64 %%flags, i64 %%mode, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_close(i64 %%fd) {
entry:
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 0, i64 0, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_read(i64 %%fd, ptr %%buf, i64 %%len) {
entry:
  %%buf_i = ptrtoint ptr %%buf to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 %%buf_i, i64 %%len, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_write(i64 %%fd, ptr %%buf, i64 %%len) {
entry:
  %%fd32 = trunc i64 %%fd to i32
%s  %%status = call i32 @__va_write_fd(i32 %%fd32, ptr %%buf, i%d %%len_w)
  %%failed = icmp ne i32 %%status, 0
  %%r = select i1 %%failed, i64 -5, i64 %%len
  ret i64 %%r
}

define i64 @__va_host_lseek(i64 %%fd, i64 %%off, i64 %%whence) {
entry:
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 %%off, i64 %%whence, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_unlink(ptr %%path, i64 %%len, i64 %%flags) {
entry:
  %%cpath_size = add i64 %%len, 1
  %%cpath_buf = alloca i8, i64 %%cpath_size
  %%cpath = call ptr @__va_host_copy_cstr(ptr %%cpath_buf, ptr %%path, i64 %%len)
  %%path_i = ptrtoint ptr %%cpath to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 -100, i64 %%path_i, i64 %%flags, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_mkdir(ptr %%path, i64 %%len, i64 %%mode) {
entry:
  %%cpath_size = add i64 %%len, 1
  %%cpath_buf = alloca i8, i64 %%cpath_size
  %%cpath = call ptr @__va_host_copy_cstr(ptr %%cpath_buf, ptr %%path, i64 %%len)
  %%path_i = ptrtoint ptr %%cpath to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 -100, i64 %%path_i, i64 %%mode, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_rename(ptr %%from, i64 %%from_len, ptr %%to, i64 %%to_len) {
entry:
  %%cfrom_size = add i64 %%from_len, 1
  %%cfrom_buf = alloca i8, i64 %%cfrom_size
  %%cfrom = call ptr @__va_host_copy_cstr(ptr %%cfrom_buf, ptr %%from, i64 %%from_len)
  %%cto_size = add i64 %%to_len, 1
  %%cto_buf = alloca i8, i64 %%cto_size
  %%cto = call ptr @__va_host_copy_cstr(ptr %%cto_buf, ptr %%to, i64 %%to_len)
  %%from_i = ptrtoint ptr %%cfrom to i64
  %%to_i = ptrtoint ptr %%cto to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 -100, i64 %%from_i, i64 -100, i64 %%to_i, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_exists(ptr %%path, i64 %%len) {
entry:
  %%cpath_size = add i64 %%len, 1
  %%cpath_buf = alloca i8, i64 %%cpath_size
  %%cpath = call ptr @__va_host_copy_cstr(ptr %%cpath_buf, ptr %%path, i64 %%len)
  %%path_i = ptrtoint ptr %%cpath to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 -100, i64 %%path_i, i64 0, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_file_size(i64 %%fd) {
entry:
  %%stat = alloca [144 x i8]
  %%stat_i = ptrtoint ptr %%stat to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%fd, i64 %%stat_i, i64 0, i64 0, i64 0, i64 0)
  %%failed = icmp slt i64 %%r, 0
  br i1 %%failed, label %%err, label %%ok
err:
  ret i64 %%r
ok:
  %%size_slot = getelementptr i8, ptr %%stat, i64 48
  %%size = load i64, ptr %%size_slot
  ret i64 %%size
}

define i64 @__va_host_clock_ns(i64 %%clock) {
entry:
  %%ts = alloca [16 x i8]
  %%ts_i = ptrtoint ptr %%ts to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%clock, i64 %%ts_i, i64 0, i64 0, i64 0, i64 0)
  %%failed = icmp slt i64 %%r, 0
  br i1 %%failed, label %%err, label %%ok
err:
  ret i64 0
ok:
  %%sec = load i64, ptr %%ts
  %%nsec_slot = getelementptr i8, ptr %%ts, i64 8
  %%nsec = load i64, ptr %%nsec_slot
  %%sec_ns = mul i64 %%sec, 1000000000
  %%total = add i64 %%sec_ns, %%nsec
  ret i64 %%total
}

define i64 @__va_host_sleep_ns(i64 %%ns) {
entry:
  %%sec = sdiv i64 %%ns, 1000000000
  %%nsec = srem i64 %%ns, 1000000000
  %%ts = alloca [16 x i8]
  store i64 %%sec, ptr %%ts
  %%nsec_slot = getelementptr i8, ptr %%ts, i64 8
  store i64 %%nsec, ptr %%nsec_slot
  %%ts_i = ptrtoint ptr %%ts to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%ts_i, i64 0, i64 0, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_yield() {
entry:
  %%r = call i64 @__va_host_sys6(i64 %d, i64 0, i64 0, i64 0, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_getpid() {
entry:
  %%r = call i64 @__va_host_sys6(i64 %d, i64 0, i64 0, i64 0, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_gettid() {
entry:
  %%r = call i64 @__va_host_sys6(i64 %d, i64 0, i64 0, i64 0, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_kill(i64 %%pid, i64 %%signal) {
entry:
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%pid, i64 %%signal, i64 0, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define i64 @__va_host_wait(i64 %%pid) {
entry:
  %%status = alloca i32
  %%status_i = ptrtoint ptr %%status to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%pid, i64 %%status_i, i64 0, i64 0, i64 0, i64 0)
  %%failed = icmp slt i64 %%r, 0
  br i1 %%failed, label %%err, label %%ok
err:
  ret i64 %%r
ok:
  %%raw = load i32, ptr %%status
  %%exited = and i32 %%raw, 127
  %%is_exit = icmp eq i32 %%exited, 0
  %%code = lshr i32 %%raw, 8
  %%code64 = sext i32 %%code to i64
  %%signal = and i32 %%raw, 127
  %%signal64 = sext i32 %%signal to i64
  %%neg_signal = sub i64 0, %%signal64
  %%result = select i1 %%is_exit, i64 %%code64, i64 %%neg_signal
  ret i64 %%result
}

define i64 @__va_host_arg_count() {
entry:
  %%argc = load i64, ptr @__va_argc
  ret i64 %%argc
}

define ptr @__va_host_arg_ptr(i64 %%index) {
entry:
  %%argc = load i64, ptr @__va_argc
  %%argv = load ptr, ptr @__va_argv
  %%in_range = icmp ult i64 %%index, %%argc
  %%has_argv = icmp ne ptr %%argv, null
  %%ok = and i1 %%in_range, %%has_argv
  br i1 %%ok, label %%go, label %%none
none:
  ret ptr null
go:
  %%slot = getelementptr ptr, ptr %%argv, i64 %%index
  %%value = load ptr, ptr %%slot
  ret ptr %%value
}

define ptr @__va_host_env_ptr(ptr %%name, i64 %%len) {
entry:
  %%envp = load ptr, ptr @__va_envp
  %%isnull = icmp eq ptr %%envp, null
  br i1 %%isnull, label %%none, label %%loop
none:
  ret ptr null
loop:
  %%i = phi i64 [0, %%entry], [%%next, %%cont]
  %%slot = getelementptr ptr, ptr %%envp, i64 %%i
  %%entry_ptr = load ptr, ptr %%slot
  %%done = icmp eq ptr %%entry_ptr, null
  br i1 %%done, label %%none, label %%compare
compare:
  %%cmp = call i32 @__va_memcmp(ptr %%entry_ptr, ptr %%name, i64 %%len)
  %%eq_slot = getelementptr i8, ptr %%entry_ptr, i64 %%len
  %%eq_char = load i8, ptr %%eq_slot
  %%is_eq = icmp eq i8 %%eq_char, 61
  %%name_eq = icmp eq i32 %%cmp, 0
  %%match = and i1 %%name_eq, %%is_eq
  br i1 %%match, label %%found, label %%cont
found:
  %%value_slot = getelementptr i8, ptr %%entry_ptr, i64 %%len
  %%value = getelementptr i8, ptr %%value_slot, i64 1
  ret ptr %%value
cont:
  %%next = add i64 %%i, 1
  br label %%loop
}

define void @__va_host_exit(i64 %%code) noreturn {
entry:
  %%code32 = trunc i64 %%code to i32
  call void @__va_exit(i32 %%code32)
  call void @llvm.trap()
  ret void
}

define i64 @__va_host_cwd(ptr %%buf, i64 %%len) {
entry:
  %%buf_i = ptrtoint ptr %%buf to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%buf_i, i64 %%len, i64 0, i64 0, i64 0, i64 0)
  %%failed = icmp slt i64 %%r, 0
  br i1 %%failed, label %%err, label %%ok
err:
  ret i64 %%r
ok:
  %%n = call i64 @__va_host_strlen(ptr %%buf)
  ret i64 %%n
}

define i64 @__va_host_cpu_count() {
entry:
  %%mask = alloca [128 x i8]
  call void @llvm.memset.p0.i64(ptr %%mask, i8 0, i64 128, i1 false)
  %%mask_i = ptrtoint ptr %%mask to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 0, i64 128, i64 %%mask_i, i64 0, i64 0, i64 0)
  %%failed = icmp sle i64 %%r, 0
  br i1 %%failed, label %%fallback, label %%count
fallback:
  ret i64 1
count:
  br label %%loop
loop:
  %%i = phi i64 [0, %%count], [%%next, %%body]
  %%total = phi i64 [0, %%count], [%%total_next, %%body]
  %%done = icmp uge i64 %%i, 16
  br i1 %%done, label %%out, label %%body
body:
  %%slot = getelementptr i64, ptr %%mask, i64 %%i
  %%word = load i64, ptr %%slot
  %%bits = call i64 @llvm.ctpop.i64(i64 %%word)
  %%total_next = add i64 %%total, %%bits
  %%next = add i64 %%i, 1
  br label %%loop
out:
  %%zero = icmp eq i64 %%total, 0
  %%result = select i1 %%zero, i64 1, i64 %%total
  ret i64 %%result
}

define i64 @__va_host_spawn(ptr %%path, i64 %%path_len, ptr %%args, i64 %%arg_count) {
entry:
  %%pid = call i64 @__va_host_sys6(i64 %d, i64 0, i64 0, i64 0, i64 0, i64 0, i64 0)
  %%failed = icmp slt i64 %%pid, 0
  br i1 %%failed, label %%err, label %%check_child
err:
  ret i64 %%pid
check_child:
  %%is_child = icmp eq i64 %%pid, 0
  br i1 %%is_child, label %%child, label %%parent
parent:
  ret i64 %%pid
child:
  %%cpath_size = add i64 %%path_len, 1
  %%cpath_buf = alloca i8, i64 %%cpath_size
  %%cpath = call ptr @__va_host_copy_cstr(ptr %%cpath_buf, ptr %%path, i64 %%path_len)
  %%argv_size = add i64 %%arg_count, 2
  %%argv = alloca ptr, i64 %%argv_size
  store ptr %%cpath, ptr %%argv
  br label %%copy_loop
copy_loop:
  %%i = phi i64 [0, %%child], [%%next_i, %%copy_body]
  %%done = icmp uge i64 %%i, %%arg_count
  br i1 %%done, label %%exec, label %%copy_body
copy_body:
  %%arg_slot = getelementptr { ptr, i64 }, ptr %%args, i64 %%i
  %%arg_ptr = load ptr, ptr %%arg_slot
  %%arg_len_slot = getelementptr { ptr, i64 }, ptr %%args, i64 %%i
  %%arg_len_ptr = getelementptr i8, ptr %%arg_len_slot, i64 8
  %%arg_len = load i64, ptr %%arg_len_ptr
  %%carg_size = add i64 %%arg_len, 1
  %%carg_buf = alloca i8, i64 %%carg_size
  %%carg = call ptr @__va_host_copy_cstr(ptr %%carg_buf, ptr %%arg_ptr, i64 %%arg_len)
  %%dest_index = add i64 %%i, 1
  %%dest = getelementptr ptr, ptr %%argv, i64 %%dest_index
  store ptr %%carg, ptr %%dest
  %%next_i = add i64 %%i, 1
  br label %%copy_loop
exec:
  %%null_index = add i64 %%arg_count, 1
  %%null_slot = getelementptr ptr, ptr %%argv, i64 %%null_index
  store ptr null, ptr %%null_slot
  %%envp = load ptr, ptr @__va_envp
  %%cpath_i = ptrtoint ptr %%cpath to i64
  %%argv_i = ptrtoint ptr %%argv to i64
  %%envp_i = ptrtoint ptr %%envp to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%cpath_i, i64 %%argv_i, i64 %%envp_i, i64 0, i64 0, i64 0)
  call void @__va_host_exit(i64 127)
  ret i64 %%r
}
|}
      (nr (fun x -> x.openat))
      (nr (fun x -> x.close))
      (nr (fun x -> x.read))
      (if bits = 64 then "  %len_w = add i64 %len, 0\n"
       else Printf.sprintf "  %%len_w = trunc i64 %%len to i%d\n" bits)
      bits
      (nr (fun x -> x.lseek))
      (nr (fun x -> x.unlinkat))
      (nr (fun x -> x.mkdirat))
      (nr (fun x -> x.renameat))
      (nr (fun x -> x.faccessat))
      (nr (fun x -> x.fstat))
      (nr (fun x -> x.clock_gettime))
      (nr (fun x -> x.nanosleep))
      (nr (fun x -> x.sched_yield))
      (nr (fun x -> x.getpid))
      (nr (fun x -> x.gettid))
      (nr (fun x -> x.kill))
      (nr (fun x -> x.wait4))
      (nr (fun x -> x.getcwd))
      (nr (fun x -> x.sched_getaffinity))
      (nr (fun x -> x.fork))
      (nr (fun x -> x.execve))
  ^ (let vm =
       match t.os with
       | Target.Linux ->
           Printf.sprintf
             {|
define i64 @__va_host_page_size() {
entry:
  %%envp = load ptr, ptr @__va_envp
  %%isnull = icmp eq ptr %%envp, null
  br i1 %%isnull, label %%fallback, label %%scan
scan:
  %%i = phi i64 [0, %%entry], [%%next_i, %%scan]
  %%slot = getelementptr ptr, ptr %%envp, i64 %%i
  %%entry_ptr = load ptr, ptr %%slot
  %%done = icmp eq ptr %%entry_ptr, null
  %%next_i = add i64 %%i, 1
  br i1 %%done, label %%aux, label %%scan
aux:
  %%base = add i64 %%i, 1
  br label %%aux_loop
aux_loop:
  %%j = phi i64 [%%base, %%aux], [%%next_j, %%aux_body]
  %%key_slot = getelementptr ptr, ptr %%envp, i64 %%j
  %%key = ptrtoint ptr %%key_slot to i64
  %%key_val_slot = getelementptr i64, ptr %%envp, i64 %%j
  %%key_val = load i64, ptr %%key_val_slot
  %%is_end = icmp eq i64 %%key_val, 0
  br i1 %%is_end, label %%fallback, label %%aux_body
aux_body:
  %%val_index = add i64 %%j, 1
  %%val_slot = getelementptr i64, ptr %%envp, i64 %%val_index
  %%val = load i64, ptr %%val_slot
  %%is_pagesz = icmp eq i64 %%key_val, 6
  %%next_j = add i64 %%j, 2
  br i1 %%is_pagesz, label %%found, label %%aux_loop
found:
  %%bad = icmp sle i64 %%val, 0
  %%result = select i1 %%bad, i64 4096, i64 %%val
  ret i64 %%result
fallback:
  ret i64 4096
}

define ptr @__va_host_mmap(i64 %%len) {
entry:
  %%r = call i64 @__va_host_sys6(i64 %d, i64 0, i64 %%len, i64 3, i64 34, i64 -1, i64 0)
  %%failed = icmp slt i64 %%r, 0
  %%too_low = icmp sgt i64 %%r, -4096
  %%is_err = and i1 %%failed, %%too_low
  br i1 %%is_err, label %%err, label %%ok
err:
  ret ptr null
ok:
  %%p = inttoptr i64 %%r to ptr
  ret ptr %%p
}

define i64 @__va_host_munmap(ptr %%p, i64 %%len) {
entry:
  %%addr = ptrtoint ptr %%p to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%addr, i64 %%len, i64 0, i64 0, i64 0, i64 0)
  ret i64 %%r
}

define ptr @__va_host_mremap(ptr %%p, i64 %%old, i64 %%new) {
entry:
  %%addr = ptrtoint ptr %%p to i64
  %%r = call i64 @__va_host_sys6(i64 %d, i64 %%addr, i64 %%old, i64 %%new, i64 1, i64 0, i64 0)
  %%failed = icmp slt i64 %%r, 0
  %%too_low = icmp sgt i64 %%r, -4096
  %%is_err = and i1 %%failed, %%too_low
  br i1 %%is_err, label %%err, label %%ok
err:
  ret ptr null
ok:
  %%q = inttoptr i64 %%r to ptr
  ret ptr %%q
}
|}
             (nr (fun x -> x.mmap))
             (nr (fun x -> x.munmap))
             (nr (fun x -> x.mremap))
       | Target.Windows ->
           {|
declare ptr @VirtualAlloc(ptr, i64, i32, i32)
declare i32 @VirtualFree(ptr, i64, i32)
declare void @GetSystemInfo(ptr)

define i64 @__va_host_page_size() {
entry:
  %info = alloca [64 x i8]
  call void @GetSystemInfo(ptr %info)
  %slot = getelementptr i8, ptr %info, i64 4
  %size = load i32, ptr %slot
  %wide = zext i32 %size to i64
  %bad = icmp eq i64 %wide, 0
  %result = select i1 %bad, i64 4096, i64 %wide
  ret i64 %result
}

define ptr @__va_host_mmap(i64 %len) {
entry:
  %p = call ptr @VirtualAlloc(ptr null, i64 %len, i32 12288, i32 4)
  ret ptr %p
}

define i64 @__va_host_munmap(ptr %p, i64 %len) {
entry:
  %ok = call i32 @VirtualFree(ptr %p, i64 0, i32 32768)
  %failed = icmp eq i32 %ok, 0
  %r = select i1 %failed, i64 -1, i64 0
  ret i64 %r
}

define ptr @__va_host_mremap(ptr %p, i64 %old, i64 %new) {
entry:
  ret ptr null
}
|}
       | Target.Macos | Target.Freebsd ->
           Printf.sprintf
             {|
declare ptr @mmap(ptr, i64, i32, i32, i32, i64)
declare i32 @munmap(ptr, i64)

define i64 @__va_host_page_size() {
entry:
  ret i64 %d
}

define ptr @__va_host_mmap(i64 %%len) {
entry:
  %%p = call ptr @mmap(ptr null, i64 %%len, i32 3, i32 4098, i32 -1, i64 0)
  %%addr = ptrtoint ptr %%p to i64
  %%failed = icmp eq i64 %%addr, -1
  br i1 %%failed, label %%err, label %%ok
err:
  ret ptr null
ok:
  ret ptr %%p
}

define i64 @__va_host_munmap(ptr %%p, i64 %%len) {
entry:
  %%r = call i32 @munmap(ptr %%p, i64 %%len)
  %%wide = sext i32 %%r to i64
  ret i64 %%wide
}

define ptr @__va_host_mremap(ptr %%p, i64 %%old, i64 %%new) {
entry:
  ret ptr null
}
|}
             (if t.os = Target.Macos then 16384 else 4096)
       | Target.Wasi | Target.Freestanding ->
           Printf.sprintf
             {|
define i64 @__va_host_page_size() {
entry:
  ret i64 %d
}

define ptr @__va_host_mmap(i64 %%len) {
entry:
  ret ptr null
}

define i64 @__va_host_munmap(ptr %%p, i64 %%len) {
entry:
  ret i64 -38
}

define ptr @__va_host_mremap(ptr %%p, i64 %%old, i64 %%new) {
entry:
  ret ptr null
}
|}
             (if t.os = Target.Wasi then 65536 else 4096)
     in
     (* Three-state futex lock on Linux: 0 free, 1 held with no
        waiters, 2 held with waiters. Unlock only pays the futex
        wake syscall when a waiter actually exists; the previous
        two-state version woke unconditionally, costing one
        syscall per unlock (two per GPA alloc/free pair). *)
     let lock =
       if t.os = Target.Linux && not t.freestanding then
         {|
define void @__va_host_lock(ptr %word) {
entry:
  %pair = cmpxchg ptr %word, i32 0, i32 1 acquire monotonic, align 4
  %got = extractvalue { i32, i1 } %pair, 1
  br i1 %got, label %done, label %slow
slow:
  %old = atomicrmw xchg ptr %word, i32 2 acquire, align 4
  %free = icmp eq i32 %old, 0
  br i1 %free, label %done, label %wait
wait:
  call void @__va_futex_wait(ptr %word, i32 2)
  br label %slow
done:
  ret void
}

define void @__va_host_unlock(ptr %word) {
entry:
  %old = atomicrmw xchg ptr %word, i32 0 acq_rel, align 4
  %waiters = icmp eq i32 %old, 2
  br i1 %waiters, label %wake, label %done
wake:
  call void @__va_futex_wake(ptr %word)
  br label %done
done:
  ret void
}
|}
       else
         {|
define void @__va_host_lock(ptr %word) {
entry:
  br label %try
try:
  %old = atomicrmw xchg ptr %word, i32 1 acquire, align 4
  %got = icmp eq i32 %old, 0
  br i1 %got, label %done, label %try
done:
  ret void
}

define void @__va_host_unlock(ptr %word) {
entry:
  store atomic i32 0, ptr %word release, align 4
  ret void
}
|}
     in
     vm ^ lock)
  ^ Printf.sprintf
      {|
define { i32, i8 } @__va_fmt_writer_result(ptr %%state, ptr %%writer, i32 %%status) {
entry:
  %%bad_status = icmp ne i32 %%status, 0
  br i1 %%bad_status, label %%err, label %%go
err:
  ret { i32, i8 } { i32 1, i8 0 }
go:
  %%buf_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 0
  %%buf_ptr = load ptr, ptr %%buf_slot
  %%pos_slot = getelementptr { ptr, i%d, i%d, ptr, i32 }, ptr %%state, i64 0, i32 2
  %%buf_pos = load i%d, ptr %%pos_slot
  %%ctx = load ptr, ptr %%writer
  %%fn_slot = getelementptr i8, ptr %%writer, i64 %d
  %%write_fn = load ptr, ptr %%fn_slot
  %%env_slot = getelementptr i8, ptr %%writer, i64 %d
  %%write_env = load ptr, ptr %%env_slot
  %%slice0 = insertvalue { ptr, i%d } zeroinitializer, ptr %%buf_ptr, 0
  %%slice = insertvalue { ptr, i%d } %%slice0, i%d %%buf_pos, 1
  %%written = call { i32, i%d } %%write_fn(ptr %%write_env, ptr %%ctx, { ptr, i%d } %%slice)
  %%tag = extractvalue { i32, i%d } %%written, 0
  %%failed = icmp ne i32 %%tag, 0
  %%result_tag = select i1 %%failed, i32 1, i32 0
  %%a = insertvalue { i32, i8 } zeroinitializer, i32 %%result_tag, 0
  ret { i32, i8 } %%a
}
|}
      bits bits bits bits bits (bits / 8) (bits / 4) bits bits bits bits bits
      bits

(* Freestanding: hosted helpers are omitted. Stdlib bodies that
   reference them still link, so each symbol is a trap stub; calling
   one is unreachable in checked freestanding code because hosted
   imports/members are rejected before codegen. *)
let emit_stubs (_t : Target.t) =
  let stub ret name args =
    Printf.sprintf
      "define %s @%s(%s) {\nentry:\n  call void @llvm.trap()\n  ret %s\n}\n" ret
      name args
      (match ret with "void" -> "void" | "ptr" -> "ptr null" | r -> r ^ " 0")
  in
  String.concat ""
    [
      stub "i64" "__va_host_sys6"
        "i64 %nr, i64 %a, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f";
      stub "i64" "__va_host_strlen" "ptr %p";
      stub "ptr" "__va_host_copy_cstr" "ptr %buf, ptr %p, i64 %len";
      stub "i64" "__va_host_open" "ptr %path, i64 %len, i64 %flags, i64 %mode";
      stub "i64" "__va_host_close" "i64 %fd";
      stub "i64" "__va_host_read" "i64 %fd, ptr %buf, i64 %len";
      stub "i64" "__va_host_write" "i64 %fd, ptr %buf, i64 %len";
      stub "i64" "__va_host_lseek" "i64 %fd, i64 %off, i64 %whence";
      stub "i64" "__va_host_unlink" "ptr %path, i64 %len, i64 %flags";
      stub "i64" "__va_host_mkdir" "ptr %path, i64 %len, i64 %mode";
      stub "i64" "__va_host_rename"
        "ptr %from, i64 %from_len, ptr %to, i64 %to_len";
      stub "i64" "__va_host_exists" "ptr %path, i64 %len";
      stub "i64" "__va_host_file_size" "i64 %fd";
      stub "i64" "__va_host_clock_ns" "i64 %clock";
      stub "i64" "__va_host_sleep_ns" "i64 %ns";
      stub "i64" "__va_host_yield" "";
      stub "i64" "__va_host_getpid" "";
      stub "i64" "__va_host_gettid" "";
      stub "i64" "__va_host_kill" "i64 %pid, i64 %signal";
      stub "i64" "__va_host_wait" "i64 %pid";
      stub "i64" "__va_host_arg_count" "";
      stub "ptr" "__va_host_arg_ptr" "i64 %index";
      stub "ptr" "__va_host_env_ptr" "ptr %name, i64 %len";
      stub "void" "__va_host_exit" "i64 %code";
      stub "i64" "__va_host_cwd" "ptr %buf, i64 %len";
      stub "i64" "__va_host_cpu_count" "";
      stub "i64" "__va_host_spawn"
        "ptr %path, i64 %path_len, ptr %args, i64 %arg_count";
      stub "i64" "__va_host_page_size" "";
      stub "ptr" "__va_host_mmap" "i64 %len";
      stub "i64" "__va_host_munmap" "ptr %p, i64 %len";
      stub "ptr" "__va_host_mremap" "ptr %p, i64 %old, i64 %new";
    ]
  ^ {|
define void @__va_host_lock(ptr %word) {
entry:
  br label %try
try:
  %old = atomicrmw xchg ptr %word, i32 1 acquire, align 4
  %got = icmp eq i32 %old, 0
  br i1 %got, label %done, label %try
done:
  ret void
}

define void @__va_host_unlock(ptr %word) {
entry:
  store atomic i32 0, ptr %word release, align 4
  ret void
}
|}
