(* The message is built into a thread-local buffer (where the panic
   state itself is thread-local) so it survives unwinding to the
   panic printer: "index out of bounds: vector offset O with N lanes
   exceeds slice length L". *)

let emit (t : Va_base.Target.t) =
  let bits = t.Va_base.Target.ptr_bits in
  let tls =
    if Llvm_emit_thread.is_linux_x86_64 t then "thread_local(localexec) "
    else ""
  in
  Printf.sprintf
    {|@__va_str_vec_bounds_1 = private unnamed_addr constant [36 x i8] c"index out of bounds: vector offset \00"
@__va_str_vec_bounds_2 = private unnamed_addr constant [7 x i8] c" with \00"
@__va_str_vec_bounds_3 = private unnamed_addr constant [29 x i8] c" lanes exceeds slice length \00"
@__va_panic_vec_buf = internal %sglobal [160 x i8] zeroinitializer

define internal i64 @__va_panic_buf_append(ptr %%buf, i64 %%pos, ptr %%src, i64 %%len) {
entry:
  br label %%loop
loop:
  %%i = phi i64 [0, %%entry], [%%next, %%body]
  %%done = icmp uge i64 %%i, %%len
  br i1 %%done, label %%append_done, label %%body
body:
  %%sp = getelementptr i8, ptr %%src, i64 %%i
  %%byte = load i8, ptr %%sp
  %%at = add i64 %%pos, %%i
  %%dp = getelementptr i8, ptr %%buf, i64 %%at
  store i8 %%byte, ptr %%dp
  %%next = add i64 %%i, 1
  br label %%loop
append_done:
  %%end = add i64 %%pos, %%len
  ret i64 %%end
}

define internal i64 @__va_panic_buf_append_u64(ptr %%buf, i64 %%pos, i64 %%value) {
entry:
  %%digits = alloca [20 x i8]
  %%end = getelementptr i8, ptr %%digits, i64 20
  br label %%loop
loop:
  %%cur = phi ptr [%%end, %%entry], [%%prev, %%body]
  %%v = phi i64 [%%value, %%entry], [%%q, %%body]
  %%q = udiv i64 %%v, 10
  %%r = urem i64 %%v, 10
  %%digit = add i64 %%r, 48
  %%digit8 = trunc i64 %%digit to i8
  %%prev = getelementptr i8, ptr %%cur, i64 -1
  store i8 %%digit8, ptr %%prev
  %%more = icmp ne i64 %%q, 0
  br i1 %%more, label %%body, label %%done
body:
  br label %%loop
done:
  %%endint = ptrtoint ptr %%end to i64
  %%startint = ptrtoint ptr %%prev to i64
  %%len = sub i64 %%endint, %%startint
  %%next = call i64 @__va_panic_buf_append(ptr %%buf, i64 %%pos, ptr %%prev, i64 %%len)
  ret i64 %%next
}

define void @__va_panic_set_vec_bounds(i64 %%offset, i64 %%lanes, i64 %%len, ptr %%fn, i%d %%fnlen) cold {
entry:
  %%p1 = call i64 @__va_panic_buf_append(ptr @__va_panic_vec_buf, i64 0, ptr @__va_str_vec_bounds_1, i64 35)
  %%p2 = call i64 @__va_panic_buf_append_u64(ptr @__va_panic_vec_buf, i64 %%p1, i64 %%offset)
  %%p3 = call i64 @__va_panic_buf_append(ptr @__va_panic_vec_buf, i64 %%p2, ptr @__va_str_vec_bounds_2, i64 6)
  %%p4 = call i64 @__va_panic_buf_append_u64(ptr @__va_panic_vec_buf, i64 %%p3, i64 %%lanes)
  %%p5 = call i64 @__va_panic_buf_append(ptr @__va_panic_vec_buf, i64 %%p4, ptr @__va_str_vec_bounds_3, i64 28)
  %%p6 = call i64 @__va_panic_buf_append_u64(ptr @__va_panic_vec_buf, i64 %%p5, i64 %%len)
  %%msglen = %s i64 %%p6%s
  call void @__va_panic_set(ptr @__va_panic_vec_buf, i%d %%msglen, ptr %%fn, i%d %%fnlen)
  ret void
}

define void @__va_panic_set_vec_bounds_signed(i64 %%offset, i64 %%lanes, i64 %%len, ptr %%fn, i%d %%fnlen) cold {
entry:
  %%neg = icmp slt i64 %%offset, 0
  br i1 %%neg, label %%negative, label %%positive
negative:
  %%mag = sub i64 0, %%offset
  br label %%build
positive:
  br label %%build
build:
  %%magnitude = phi i64 [%%mag, %%negative], [%%offset, %%positive]
  %%p1 = call i64 @__va_panic_buf_append(ptr @__va_panic_vec_buf, i64 0, ptr @__va_str_vec_bounds_1, i64 35)
  %%signlen = select i1 %%neg, i64 1, i64 0
  %%signat = getelementptr i8, ptr @__va_panic_vec_buf, i64 %%p1
  store i8 45, ptr %%signat
  %%p1s = add i64 %%p1, %%signlen
  %%p2 = call i64 @__va_panic_buf_append_u64(ptr @__va_panic_vec_buf, i64 %%p1s, i64 %%magnitude)
  %%p3 = call i64 @__va_panic_buf_append(ptr @__va_panic_vec_buf, i64 %%p2, ptr @__va_str_vec_bounds_2, i64 6)
  %%p4 = call i64 @__va_panic_buf_append_u64(ptr @__va_panic_vec_buf, i64 %%p3, i64 %%lanes)
  %%p5 = call i64 @__va_panic_buf_append(ptr @__va_panic_vec_buf, i64 %%p4, ptr @__va_str_vec_bounds_3, i64 28)
  %%p6 = call i64 @__va_panic_buf_append_u64(ptr @__va_panic_vec_buf, i64 %%p5, i64 %%len)
  %%msglen = %s i64 %%p6%s
  call void @__va_panic_set(ptr @__va_panic_vec_buf, i%d %%msglen, ptr %%fn, i%d %%fnlen)
  ret void
}
|}
    tls bits
    (if bits = 64 then "add" else "trunc")
    (if bits = 64 then ", 0" else " to i" ^ string_of_int bits)
    bits bits bits
    (if bits = 64 then "add" else "trunc")
    (if bits = 64 then ", 0" else " to i" ^ string_of_int bits)
    bits bits
