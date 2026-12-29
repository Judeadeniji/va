(* Owned backdrop nodes: the node storage comes from the caller's
   allocator (see [backdrop.with_cancel(alloc)] in the standard
   library) and is initialized in place here. Logical closure never
   returns the storage to the allocator: the node is quarantined
   until allocator teardown, so view copies taken before the final
   close observe Canceled instead of dangling. The ownership
   reference count lives at offset 48 in the node layout
   ({state, parent, deadline, wake_fd, lock, watchers, refs});
   child/deadline/scope nodes carry a count of zero and are never
   retained or released. Clone and close are atomic acq_rel so
   concurrent clones and closes on different threads are safe;
   only the final release cancels, through the same close path a
   [CancelSource.close()] takes. *)

let owned_ir =
  {|
define void @__va_backdrop_init(ptr %node, ptr %parent, i64 %deadline, i64 %refs) {
entry:
  store i64 0, ptr %node
  %pp = getelementptr i8, ptr %node, i64 8
  store ptr %parent, ptr %pp
  %dp = getelementptr i8, ptr %node, i64 16
  store i64 %deadline, ptr %dp
  %wp = getelementptr i8, ptr %node, i64 24
  store i64 -1, ptr %wp
  %lp = getelementptr i8, ptr %node, i64 32
  store i32 0, ptr %lp
  %cp = getelementptr i8, ptr %node, i64 40
  store i64 0, ptr %cp
  %rp = getelementptr i8, ptr %node, i64 48
  store i64 %refs, ptr %rp
  ret void
}
define void @__va_backdrop_retain(ptr %node) {
entry:
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %inc
inc:
  %rp = getelementptr i8, ptr %node, i64 48
  %old = atomicrmw add ptr %rp, i64 1 acq_rel, align 8
  br label %done
done:
  ret void
}
define void @__va_backdrop_release(ptr %node) {
entry:
  %isnull = icmp eq ptr %node, null
  br i1 %isnull, label %done, label %dec
dec:
  %rp = getelementptr i8, ptr %node, i64 48
  %old = atomicrmw sub ptr %rp, i64 1 acq_rel, align 8
  %final = icmp eq i64 %old, 1
  br i1 %final, label %close, label %done
close:
  call void @__va_backdrop_close(ptr %node)
  br label %done
done:
  ret void
}
|}
