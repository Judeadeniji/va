open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value
module Abi = Llvm_emit_abi

let align_up n a = if a <= 1 then n else (n + a - 1) / a * a

let gep_i8 st base off =
  let r = S.fresh st in
  S.line st
    (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %d" r base off);
  r

let emit_thread_call st (result : Mir.value) origin args =
  let ctx = st.S.env.ctx in
  match (origin, args) with
  | "thread.spawn", closure :: rest ->
      let fn_ty =
        match closure.Mir.vty with
        | Hir.Ty_fn f -> f
        | _ ->
            {
              Hir.params = [];
              ret = Hir.Ty_void;
              variadic = false;
              comptime_params = [];
            }
      in
      let agg = S.operand st closure in
      let fn_op = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 0" fn_op agg);
      let env_op = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 1" env_op agg);
      let arg_values =
        if fn_ty.Hir.params = [] then []
        else
          match rest with
          | [ tuple ] -> (
              match tuple.Mir.vty with
              | Hir.Ty_tuple elems ->
                  List.mapi
                    (fun i elem ->
                      let r = S.fresh st in
                      S.line st
                        (Printf.sprintf "  %s = extractvalue %s %s, %d" r
                           (T.llvm_ty ctx tuple.Mir.vty)
                           (S.operand st tuple) i);
                      (elem, r))
                    elems
              | ty -> [ (ty, S.operand st tuple) ])
          | _ -> List.map (fun a -> (a.Mir.vty, S.operand st a)) rest
      in
      (* Argument offsets in the state block, from 1024. *)
      let arg_offsets =
        let off = ref 16384 in
        List.map
          (fun (ty, op) ->
            let size, align = T.size_align ctx ty in
            off := align_up !off align;
            let o = !off in
            off := o + size;
            (ty, op, o))
          arg_values
      in
      st.S.env.S.tramp_counter <- st.S.env.S.tramp_counter + 1;
      let tramp =
        Printf.sprintf "__va_tramp_%s_%d"
          (T.sanitize st.S.fn.Mir.fname)
          st.S.env.S.tramp_counter
      in
      let buf = st.S.env.S.pending_defs in
      let line s =
        Buffer.add_string buf s;
        Buffer.add_char buf '\n'
      in
      line (Printf.sprintf "define internal i32 @%s(ptr %%state) {" tramp);
      line "entry:";
      line "  store i32 0, ptr @__va_panic_flag";
      line "  call void @__va_tsan_child(ptr %state)";
      line "  %alt_slot = getelementptr i8, ptr %state, i64 56";
      line "  %alt = load ptr, ptr %alt_slot";
      line "  call void @__va_install_child_guard(ptr %alt)";
      line "  %fn_slot = getelementptr i8, ptr %state, i64 61440";
      line "  %fn = load ptr, ptr %fn_slot";
      line "  %env_slot = getelementptr i8, ptr %state, i64 61448";
      line "  %env = load ptr, ptr %env_slot";
      let large_ret = Abi.is_large_internal ctx fn_ty.Hir.ret in
      if large_ret then
        line
          (Printf.sprintf "  %%res_sret = alloca %s"
             (T.llvm_ty ctx fn_ty.Hir.ret));
      let call_args =
        (if large_ret then
           [
             Printf.sprintf "ptr noalias sret(%s) %%res_sret"
               (T.llvm_ty ctx fn_ty.Hir.ret);
           ]
         else [])
        @ "ptr %env"
          :: List.concat_map
               (fun (i, (ty, _, off)) ->
                 line
                   (Printf.sprintf
                      "  %%argp%d = getelementptr i8, ptr %%state, i64 %d" i off);
                 if Abi.is_large_internal ctx ty then (
                   line
                     (Printf.sprintf "  %%arg%d = load %s, ptr %%argp%d" i
                        (T.llvm_ty ctx ty) i);
                   line
                     (Printf.sprintf "  %%argc%d = alloca %s" i
                        (T.llvm_ty ctx ty));
                   line
                     (Printf.sprintf "  store %s %%arg%d, ptr %%argc%d"
                        (T.llvm_ty ctx ty) i i);
                   [ Printf.sprintf "ptr noalias readonly %%argc%d" i ])
                 else if Abi.is_two_word ty then (
                   line
                     (Printf.sprintf "  %%arg%d = load %s, ptr %%argp%d" i
                        (T.llvm_ty ctx ty) i);
                   line
                     (Printf.sprintf
                        "  %%arg%d.ptr = extractvalue %s %%arg%d, 0" i
                        (T.llvm_ty ctx ty) i);
                   line
                     (Printf.sprintf
                        "  %%arg%d.len = extractvalue %s %%arg%d, 1" i
                        (T.llvm_ty ctx ty) i);
                   [
                     Printf.sprintf "ptr %%arg%d.ptr" i;
                     Printf.sprintf "i%d %%arg%d.len" (T.ptr_bits ctx) i;
                   ])
                 else (
                   line
                     (Printf.sprintf "  %%arg%d = load %s, ptr %%argp%d" i
                        (T.llvm_ty ctx ty) i);
                   [ Printf.sprintf "%s %%arg%d" (T.llvm_ty ctx ty) i ]))
               (List.mapi (fun i a -> (i, a)) arg_offsets)
      in
      let params_text =
        String.concat ", "
          ((if large_ret then [ "ptr" ] else [])
          @ "ptr"
            :: List.concat_map
                 (fun (_, t, _) -> Abi.internal_param_tys ctx t)
                 fn_ty.Hir.params)
      in
      (match fn_ty.Hir.ret with
      | Hir.Ty_void | Hir.Ty_never ->
          line
            (Printf.sprintf "  call void (%s) %%fn(%s)" params_text
               (String.concat ", " call_args))
      | ret when large_ret ->
          line
            (Printf.sprintf "  call void (%s) %%fn(%s)" params_text
               (String.concat ", " call_args));
          line
            (Printf.sprintf "  %%res = load %s, ptr %%res_sret"
               (T.llvm_ty ctx ret));
          line "  %res_slot = getelementptr i8, ptr %state, i64 64";
          line
            (Printf.sprintf "  store %s %%res, ptr %%res_slot"
               (T.llvm_ty ctx ret))
      | ret ->
          line
            (Printf.sprintf "  %%res = call %s (%s) %%fn(%s)"
               (T.llvm_ty ctx ret) params_text
               (String.concat ", " call_args));
          line "  %res_slot = getelementptr i8, ptr %state, i64 64";
          line
            (Printf.sprintf "  store %s %%res, ptr %%res_slot"
               (T.llvm_ty ctx ret)));
      line "  %code = call i32 @__va_thread_finish(ptr %state)";
      line "  ret i32 %code";
      line "}";
      let state = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call ptr @__va_alloc_checked(i64 65536)" state);
      let stack_base = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call ptr @__va_alloc_checked(i64 1052672)"
           stack_base);
      (* Guard page at the low end of the child stack: overflow hits
         PROT_NONE instead of corrupting adjacent mappings. *)
      S.line st
        (Printf.sprintf "  call void @__va_mprotect_none(ptr %s, i64 4096)"
           stack_base);
      let stack = gep_i8 st stack_base 4096 in
      let tls = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call ptr @__va_alloc_checked(i64 131072)" tls);
      let stack_slot = gep_i8 st state 16 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" stack stack_slot);
      let stack_base_slot = gep_i8 st state 32 in
      S.line st
        (Printf.sprintf "  store ptr %s, ptr %s" stack_base stack_base_slot);
      let tls_slot = gep_i8 st state 24 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" tls tls_slot);
      let alt = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call ptr @__va_alloc_checked(i64 8192)" alt);
      let alt_slot = gep_i8 st state 56 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" alt alt_slot);
      let fn_slot = gep_i8 st state 61440 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" fn_op fn_slot);
      (* The capture environment is a frame alloca in the parent.
         Copy it into the spawn state block so an unscoped child
         never reads parent frame memory after the parent returns;
         escape analysis admits only move-crossable captures there,
         and scope children get the same snapshot semantics. A
         capture set too large for the state block gets its own
         allocation, retained like other spawn state on detach. *)
      (* Capture layout traced through local bindings and block
         parameters; escape analysis rejects a spawn whose captures
         are not visible, because failure cleanup is generated from
         this layout. *)
      let capture_tys =
        Option.value (Mir.closure_capture_tys st.S.fn closure) ~default:[]
      in
      let env_op =
        match capture_tys with
        | _ :: _ ->
            let env_ty =
              Hir.Ty_record
                (List.mapi
                   (fun i ty -> (Printf.sprintf "capture%d" i, ty, false))
                   capture_tys)
            in
            let size, _ = T.size_align ctx env_ty in
            let dst =
              if size <= 12288 then gep_i8 st state 49152
              else
                let p = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = call ptr @__va_alloc_checked(i64 %d)"
                     p size);
                p
            in
            S.line st
              (Printf.sprintf
                 "  call void @llvm.memcpy.p0.p0.i%d(ptr %s, ptr %s, i%d %d, \
                  i1 false)"
                 (T.ptr_bits ctx) dst env_op (T.ptr_bits ctx) size);
            dst
        | [] -> env_op
      in
      let env_slot = gep_i8 st state 61448 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" env_op env_slot);
      List.iter
        (fun (ty, op, off) ->
          let slot = gep_i8 st state off in
          S.line st
            (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx ty) op slot))
        arg_offsets;
      (* Clone stack slots: tramp, state, tls_base, stack_base, tls,
         alt, child_tid. The kernel writes the child tid at
         state+61464 (CLONE_CHILD_SETTID) and clears it with a futex
         wake when the thread actually exits (CLONE_CHILD_CLEARTID),
         so join can wait for real exit before freeing the child's
         stack, TLS, and state. Waiting only for the done flag raced
         the child's return path on its own stack. *)
      S.line st "  call void @__va_reap_detached()";
      let stack_top = gep_i8 st stack (1048576 - 56) in
      let slot i = gep_i8 st stack_top (i * 8) in
      S.line st (Printf.sprintf "  store ptr @%s, ptr %s" tramp (slot 0));
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" state (slot 1));
      let tls_base = gep_i8 st tls 65536 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" tls_base (slot 2));
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" stack_base (slot 3));
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" tls (slot 4));
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" alt (slot 5));
      let child_tid = gep_i8 st state 61464 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" child_tid (slot 6));
      S.line st (Printf.sprintf "  call void @__va_tsan_spawn(ptr %s)" state);
      (* If starting the child fails, the child body never runs and
         nobody else can finish the must-consume arguments and
         captures moved into this spawn: generated cleanup finishes
         each exactly once in the parent. Spawn stays infallible in
         the type system; join reports the failure as a panic. *)
      let cleanup =
        Llvm_emit_call_thread_cleanup.emit st
          ~arg_offsets:(List.map (fun (ty, _, off) -> (ty, off)) arg_offsets)
          ~capture_tys
      in
      let tid = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call i64 @__va_clone(ptr %s)" tid stack_top);
      let failed = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp slt i64 %s, 0" failed tid);
      let fail_label = S.fresh_label st "spawnfail" in
      let ok_label = S.fresh_label st "spawnok" in
      S.line st
        (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" failed fail_label
           ok_label);
      S.line st (fail_label ^ ":");
      (match cleanup with
      | Some symbol ->
          S.line st (Printf.sprintf "  call void @%s(ptr %s)" symbol state)
      | None -> ());
      S.line st (Printf.sprintf "  store i32 1, ptr %s" state);
      let done_slot = gep_i8 st state 4 in
      S.line st (Printf.sprintf "  store i32 1, ptr %s" done_slot);
      S.line st (Printf.sprintf "  br label %%%s" ok_label);
      S.line st (ok_label ^ ":");
      st.S.cur_label <- ok_label;
      S.line st
        (Printf.sprintf "  call void @__va_scope_register(ptr %s)" state);
      let handle = S.fresh st in
      S.line st
        (Printf.sprintf
           "  %s = insertvalue { ptr, ptr } zeroinitializer, ptr %s, 0" handle
           state);
      st.S.aliases <- (result.Mir.vid, handle) :: st.S.aliases;
      true
  | ("join" | "detach"), handle :: _ ->
      let agg = S.operand st handle in
      let state = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 0" state agg);
      let free_all () =
        S.line st
          (Printf.sprintf "  call void @__va_wait_thread_exit(ptr %s)" state);
        S.line st
          (Printf.sprintf "  call void @__va_scope_unregister(ptr %s)" state);
        let stack_slot = gep_i8 st state 32 in
        let stack = S.fresh st in
        S.line st (Printf.sprintf "  %s = load ptr, ptr %s" stack stack_slot);
        let tls_slot = gep_i8 st state 24 in
        let tls = S.fresh st in
        S.line st (Printf.sprintf "  %s = load ptr, ptr %s" tls tls_slot);
        S.line st
          (Printf.sprintf
             "  call void @__va_free_untracked(ptr %s, i64 1052672)" stack);
        S.line st
          (Printf.sprintf "  call void @__va_free_untracked(ptr %s, i64 131072)"
             tls);
        let alt_slot = gep_i8 st state 56 in
        let alt = S.fresh st in
        S.line st (Printf.sprintf "  %s = load ptr, ptr %s" alt alt_slot);
        S.line st
          (Printf.sprintf "  call void @__va_free_untracked(ptr %s, i64 8192)"
             alt);
        S.line st
          (Printf.sprintf "  call void @__va_free_untracked(ptr %s, i64 65536)"
             state)
      in
      (if origin = "detach" then (
         (* Inside a scope, detach does not unregister: the scope joins
            the child before it exits. *)
         let in_scope = S.fresh st in
         S.line st
           (Printf.sprintf "  %s = call i1 @__va_scope_registered(ptr %s)"
              in_scope state);
         let scoped_label = S.fresh_label st "detachscoped" in
         let real_label = S.fresh_label st "detachreal" in
         S.line st
           (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" in_scope
              scoped_label real_label);
         S.line st (scoped_label ^ ":");
         let scoped_cont = S.fresh_label st "detachscopedcont" in
         S.line st (Printf.sprintf "  br label %%%s" scoped_cont);
         S.line st (real_label ^ ":");
         S.line st (Printf.sprintf "  call void @__va_state_lock(ptr %s)" state);
         let done_slot = gep_i8 st state 4 in
         let done_v = S.fresh st in
         S.line st (Printf.sprintf "  %s = load i32, ptr %s" done_v done_slot);
         let detached_slot = gep_i8 st state 8 in
         S.line st (Printf.sprintf "  store i32 1, ptr %s" detached_slot);
         let det_old = S.fresh st in
         S.line st
           (Printf.sprintf
              "  %s = atomicrmw add ptr @__va_detached_live, i32 1 monotonic, \
               align 4"
              det_old);
         S.line st
           (Printf.sprintf "  call void @__va_state_unlock(ptr %s)" state);
         let is_done = S.fresh st in
         S.line st (Printf.sprintf "  %s = icmp ne i32 %s, 0" is_done done_v);
         let done_label = S.fresh_label st "detachdone" in
         let cont_label = S.fresh_label st "detachcont" in
         S.line st
           (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" is_done
              done_label cont_label);
         S.line st (done_label ^ ":");
         let panicked = S.fresh st in
         S.line st (Printf.sprintf "  %s = load i32, ptr %s" panicked state);
         let is_panic = S.fresh st in
         S.line st (Printf.sprintf "  %s = icmp ne i32 %s, 0" is_panic panicked);
         let panic_label = S.fresh_label st "detachpanic" in
         let free_label = S.fresh_label st "detachfree" in
         S.line st
           (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" is_panic
              panic_label free_label);
         S.line st (panic_label ^ ":");
         (* D-CON-2: unjoined panic prints and exits 101. The child's panic
           message lives in its TLS; the flag is what we have here. *)
         S.line st
           (Printf.sprintf "  call void @__va_panic_print_state(ptr %s)" state);
         S.line st "  call void @__va_exit(i32 101)";
         S.line st (Printf.sprintf "  br label %%%s" cont_label);
         S.line st (free_label ^ ":");
         free_all ();
         S.line st (Printf.sprintf "  br label %%%s" cont_label);
         S.line st (cont_label ^ ":");
         S.line st (Printf.sprintf "  br label %%%s" scoped_cont);
         S.line st (scoped_cont ^ ":");
         st.S.cur_label <- scoped_cont;
         st.S.aliases <-
           (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases)
       else
         let done_slot = gep_i8 st state 4 in
         S.line st
           (Printf.sprintf "  call void @__va_futex_wait(ptr %s, i32 0)"
              done_slot);
         S.line st (Printf.sprintf "  call void @__va_tsan_join(ptr %s)" state);
         let joined_panic = S.fresh st in
         S.line st (Printf.sprintf "  %s = load i32, ptr %s" joined_panic state);
         let joined_is_panic = S.fresh st in
         S.line st
           (Printf.sprintf "  %s = icmp ne i32 %s, 0" joined_is_panic
              joined_panic);
         let cancel_label = S.fresh_label st "joincancel" in
         let joined_label = S.fresh_label st "joinedcont" in
         S.line st
           (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" joined_is_panic
              cancel_label joined_label);
         S.line st (cancel_label ^ ":");
         S.line st "  call void @__va_scope_cancel_current()";
         S.line st (Printf.sprintf "  br label %%%s" joined_label);
         S.line st (joined_label ^ ":");
         st.S.cur_label <- joined_label;
         let payload =
           match result.Mir.vty with Hir.Ty_error_union (p, _) -> p | ty -> ty
         in
         let panicked = S.fresh st in
         S.line st (Printf.sprintf "  %s = load i32, ptr %s" panicked state);
         let slot = gep_i8 st state 64 in
         let value =
           match payload with
           | Hir.Ty_void | Hir.Ty_never -> T.zero ctx payload
           | _ ->
               let r = S.fresh st in
               S.line st
                 (Printf.sprintf "  %s = load %s, ptr %s" r
                    (T.llvm_ty ctx payload) slot);
               r
         in
         free_all ();
         let panic_tag = S.fresh st in
         let panic_base =
           T.error_tag_base ctx (Mir.decl_key [ "thread"; "PanicError" ]) + 1
         in
         S.line st
           (Printf.sprintf "  %s = select i1 %s, i32 %d, i32 0" panic_tag
              joined_is_panic panic_base);
         let agg1 = S.fresh st in
         S.line st
           (Printf.sprintf "  %s = insertvalue %s zeroinitializer, i32 %s, 0"
              agg1
              (T.llvm_ty ctx result.Mir.vty)
              panic_tag);
         let agg2 = S.fresh st in
         let payload_ll =
           match payload with
           | Hir.Ty_void | Hir.Ty_never -> "i8"
           | _ -> T.llvm_ty ctx payload
         in
         let value =
           match payload with Hir.Ty_void | Hir.Ty_never -> "0" | _ -> value
         in
         S.line st
           (Printf.sprintf "  %s = insertvalue %s %s, %s %s, 1" agg2
              (T.llvm_ty ctx result.Mir.vty)
              agg1 payload_ll value);
         st.S.aliases <- (result.Mir.vid, agg2) :: st.S.aliases);
      true
  | "thread.scope", closure :: _ ->
      S.line st "  call void @__va_scope_enter()";
      let agg = S.operand st closure in
      let fn_op = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 0" fn_op agg);
      let env_op = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 1" env_op agg);
      let fn_ty =
        match closure.Mir.vty with
        | Hir.Ty_fn f -> f
        | _ ->
            {
              Hir.params = [];
              ret = Hir.Ty_void;
              variadic = false;
              comptime_params = [];
            }
      in
      (* The scope owns a backdrop node; a closure parameter receives
         it, and it is cancelled if the closure panics so children can
         observe cancellation before the scope joins them. *)
      let bd_node = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call ptr @__va_backdrop_new(ptr null, i64 0)"
           bd_node);
      S.line st
        (Printf.sprintf "  call void @__va_scope_set_bd(ptr %s)" bd_node);
      let param_args =
        List.map
          (fun (_, pty, _) ->
            if pty = Hir.Ty_named [ "backdrop"; "Backdrop" ] then (
              let wrap = S.fresh st in
              S.line st
                (Printf.sprintf
                   "  %s = insertvalue { ptr, ptr } zeroinitializer, ptr %s, 0"
                   wrap bd_node);
              (T.llvm_ty ctx pty, wrap, pty))
            else (T.llvm_ty ctx pty, T.zero ctx pty, pty))
          fn_ty.Hir.params
      in
      let ret_ty = result.Mir.vty in
      let large_ret = Abi.is_large_internal ctx ret_ty in
      let sret_slot =
        if large_ret then (
          let slot = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx ret_ty));
          Some slot)
        else None
      in
      let tys =
        String.concat ", "
          ((if large_ret then [ "ptr" ] else [])
          @ "ptr"
            :: List.concat_map
                 (fun (_, _, pty) -> Abi.internal_param_tys ctx pty)
                 param_args)
      in
      let vals =
        String.concat ", "
          ((match sret_slot with
             | Some slot ->
                 [
                   Printf.sprintf "ptr noalias sret(%s) %s"
                     (T.llvm_ty ctx ret_ty) slot;
                 ]
             | None -> [])
          @ ("ptr " ^ env_op)
            :: List.concat_map
                 (fun (ty, v, pty) ->
                   if Abi.is_large_internal ctx pty then (
                     let slot = S.fresh st in
                     S.line st (Printf.sprintf "  %s = alloca %s" slot ty);
                     S.line st
                       (Printf.sprintf "  store %s %s, ptr %s" ty v slot);
                     [ Printf.sprintf "ptr noalias readonly %s" slot ])
                   else if Abi.is_two_word pty then (
                     let p = S.fresh st in
                     S.line st
                       (Printf.sprintf "  %s = extractvalue %s %s, 0" p ty v);
                     let n = S.fresh st in
                     S.line st
                       (Printf.sprintf "  %s = extractvalue %s %s, 1" n ty v);
                     [
                       Printf.sprintf "ptr %s" p;
                       Printf.sprintf "i%d %s" (T.ptr_bits ctx) n;
                     ])
                   else [ ty ^ " " ^ v ])
                 param_args)
      in
      let ret_val =
        match ret_ty with
        | Hir.Ty_void | Hir.Ty_never ->
            S.line st (Printf.sprintf "  call void (%s) %s(%s)" tys fn_op vals);
            T.zero ctx ret_ty
        | _ when large_ret ->
            S.line st (Printf.sprintf "  call void (%s) %s(%s)" tys fn_op vals);
            let r = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = load %s, ptr %s" r (T.llvm_ty ctx ret_ty)
                 (Option.get sret_slot));
            r
        | _ ->
            let r = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = call %s (%s) %s(%s)" r
                 (T.llvm_ty ctx ret_ty) tys fn_op vals);
            r
      in
      (* Closure panic: cancel the scope backdrop, join children, then
         propagate the panic instead of swallowing it. *)
      let flag = S.fresh st in
      S.line st (Printf.sprintf "  %s = load i32, ptr @__va_panic_flag" flag);
      let panicked = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp ne i32 %s, 0" panicked flag);
      let cancel_label = S.fresh_label st "scopecancel" in
      let join_label = S.fresh_label st "scopejoin" in
      S.line st
        (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" panicked
           cancel_label join_label);
      S.line st (cancel_label ^ ":");
      S.line st
        (Printf.sprintf "  call void @__va_backdrop_cancel(ptr %s)" bd_node);
      S.line st (Printf.sprintf "  br label %%%s" join_label);
      S.line st (join_label ^ ":");
      S.line st (Printf.sprintf "  call void @__va_scope_exit(ptr %s)" bd_node);
      let flag2 = S.fresh st in
      S.line st (Printf.sprintf "  %s = load i32, ptr @__va_panic_flag" flag2);
      let panicked2 = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp ne i32 %s, 0" panicked2 flag2);
      let prop_label = S.fresh_label st "scopepanic" in
      let cont_label = S.fresh_label st "scopecont" in
      S.line st
        (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" panicked2
           prop_label cont_label);
      S.line st (prop_label ^ ":");
      S.line st "  call void @__va_panic_print_exit()";
      S.line st (Printf.sprintf "  br label %%%s" cont_label);
      S.line st (cont_label ^ ":");
      st.S.cur_label <- cont_label;
      st.S.aliases <- (result.Mir.vid, ret_val) :: st.S.aliases;
      true
  | _ -> false
