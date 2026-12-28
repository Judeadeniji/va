open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value
module Abi = Llvm_emit_abi

type signature = { params : Mir.ty list; ret : Mir.ty; variadic : bool }

let signature_of (callee : Mir.value) (result : Mir.value)
    (args : Mir.value list) =
  match callee.Mir.vty with
  | Hir.Ty_fn fn ->
      {
        params = List.map (fun (_, t, _) -> t) fn.Hir.params;
        ret = fn.Hir.ret;
        variadic = fn.Hir.variadic;
      }
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_optional _
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _
  | Hir.Ty_record _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
  | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      {
        params = List.map (fun a -> a.Mir.vty) args;
        ret = result.Mir.vty;
        variadic = false;
      }

let assign st (result : Mir.value) ret_ty call_text =
  match ret_ty with
  | Hir.Ty_void | Hir.Ty_never ->
      S.line st ("  " ^ call_text);
      st.S.aliases <-
        (result.Mir.vid, T.zero st.S.env.ctx result.Mir.vty) :: st.S.aliases
  | _ ->
      if T.llvm_ty st.S.env.ctx ret_ty = T.llvm_ty st.S.env.ctx result.Mir.vty
      then S.line st (Printf.sprintf "  %%v%d = %s" result.Mir.vid call_text)
      else
        let tmp = S.fresh st in
        S.line st (Printf.sprintf "  %s = %s" tmp call_text);
        let converted =
          V.convert st { result with Mir.vty = ret_ty } tmp result.Mir.vty
        in
        st.S.aliases <- (result.Mir.vid, converted) :: st.S.aliases

(* C ABI boundary coercion (D-FUN-8): aggregates travel as eightbyte
   register pieces, HFA arrays, byval/indirect copies, or sret. *)
let abi_store_agg st ty op =
  let ctx = st.S.env.ctx in
  let slot = S.fresh st in
  S.line st (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx ty));
  S.line st (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx ty) op slot);
  slot

let abi_load_piece st slot ll offset =
  if offset = 0 then (
    let r = S.fresh st in
    S.line st (Printf.sprintf "  %s = load %s, ptr %s" r ll slot);
    r)
  else
    let p = S.fresh st in
    S.line st
      (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %d" p slot offset);
    let r = S.fresh st in
    S.line st (Printf.sprintf "  %s = load %s, ptr %s" r ll p);
    r

let abi_arg_texts st (arg : Mir.value) param_ty =
  let ctx = st.S.env.ctx in
  let op = V.convert st arg (S.operand st arg) param_ty in
  match Abi.classify_arg ctx param_ty with
  | Abi.Direct lls when Abi.is_aggregate ctx param_ty ->
      let slot = abi_store_agg st param_ty op in
      List.mapi
        (fun i ll ->
          Printf.sprintf "%s %s" ll (abi_load_piece st slot ll (i * 8)))
        lls
  | Abi.Direct [ ll ] ->
      let op =
        match param_ty with
        | Hir.Ty_bool ->
            let r = S.fresh st in
            S.line st (Printf.sprintf "  %s = zext i1 %s to i8" r op);
            r
        | _ -> op
      in
      [ Printf.sprintf "%s%s %s" ll (Abi.ext_attr param_ty) op ]
  | Abi.Direct lls -> List.map (fun ll -> Printf.sprintf "%s %s" ll op) lls
  | Abi.Indirect ->
      let slot = abi_store_agg st param_ty op in
      [ Printf.sprintf "ptr%s %s" (Abi.byval_attr ctx param_ty) slot ]
  | Abi.Sret -> [ Printf.sprintf "ptr %s" op ]

let abi_variadic_text st (arg : Mir.value) =
  (* C default argument promotions. *)
  let op = S.operand st arg in
  match arg.Mir.vty with
  | Hir.Ty_float 32 ->
      let r = S.fresh st in
      S.line st (Printf.sprintf "  %s = fpext float %s to double" r op);
      Printf.sprintf "double %s" r
  | Hir.Ty_bool ->
      let r = S.fresh st in
      S.line st (Printf.sprintf "  %s = zext i1 %s to i32" r op);
      Printf.sprintf "i32 %s" r
  | Hir.Ty_int (Hir.I8 | Hir.I16) ->
      let r = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = sext %s %s to i32" r
           (T.llvm_ty st.S.env.ctx arg.Mir.vty)
           op);
      Printf.sprintf "i32 %s" r
  | Hir.Ty_int (Hir.U8 | Hir.U16) ->
      let r = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = zext %s %s to i32" r
           (T.llvm_ty st.S.env.ctx arg.Mir.vty)
           op);
      Printf.sprintf "i32 %s" r
  | _ -> Printf.sprintf "%s %s" (T.llvm_ty st.S.env.ctx arg.Mir.vty) op

let emit_extern_call st (result : Mir.value) callee_op sig_ args =
  let ctx = st.S.env.ctx in
  let fixed_texts =
    List.concat
      (List.mapi
         (fun i (arg : Mir.value) ->
           match List.nth_opt sig_.params i with
           | Some param_ty -> abi_arg_texts st arg param_ty
           | None -> [ abi_variadic_text st arg ])
         args)
  in
  let fixed_texts =
    if List.length args < List.length sig_.params then
      fixed_texts
      @ List.concat_map
          (fun p ->
            match Abi.classify_arg ctx p with
            | Abi.Direct lls ->
                List.map (fun ll -> Printf.sprintf "%s zeroinitializer" ll) lls
            | Abi.Indirect | Abi.Sret -> [ "ptr null" ])
          (List.filteri (fun i _ -> i >= List.length args) sig_.params)
    else fixed_texts
  in
  let params_text =
    let sret =
      match Abi.classify_ret ctx sig_.ret with
      | Abi.Sret -> [ "ptr" ]
      | Abi.Direct _ | Abi.Indirect -> []
    in
    String.concat ", " (sret @ Abi.param_type_texts ctx sig_.params)
    ^ if sig_.variadic then ", ..." else ""
  in
  let ret_text = Abi.ret_decl_text ctx sig_.ret in
  match Abi.classify_ret ctx sig_.ret with
  | Abi.Sret ->
      let slot = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx sig_.ret));
      S.line st
        (Printf.sprintf "  call void (%s) %s(ptr sret(%s) %s%s)" params_text
           callee_op (T.llvm_ty ctx sig_.ret) slot
           (if fixed_texts = [] then ""
            else ", " ^ String.concat ", " fixed_texts));
      let r = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = load %s, ptr %s" r (T.llvm_ty ctx sig_.ret) slot);
      st.S.aliases <- (result.Mir.vid, r) :: st.S.aliases
  | Abi.Direct lls when Abi.is_aggregate ctx sig_.ret ->
      let tmp = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call %s (%s) %s(%s)" tmp ret_text params_text
           callee_op
           (String.concat ", " fixed_texts));
      let slot = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx sig_.ret));
      List.iteri
        (fun i ll ->
          let piece =
            if List.length lls = 1 then tmp
            else
              let r = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = extractvalue %s %s, %d" r ret_text tmp i);
              r
          in
          let p =
            if i = 0 then slot
            else
              let r = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %d" r slot
                   (i * 8));
              r
          in
          S.line st (Printf.sprintf "  store %s %s, ptr %s" ll piece p))
        lls;
      let r = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = load %s, ptr %s" r (T.llvm_ty ctx sig_.ret) slot);
      st.S.aliases <- (result.Mir.vid, r) :: st.S.aliases
  | Abi.Direct _ | Abi.Indirect ->
      (match sig_.ret with
      | Hir.Ty_void | Hir.Ty_never ->
          S.line st
            (Printf.sprintf "  call void (%s) %s(%s)" params_text callee_op
               (String.concat ", " fixed_texts));
          st.S.aliases <-
            (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases
      | Hir.Ty_bool ->
          let tmp = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = call i8 (%s) %s(%s)" tmp params_text
               callee_op
               (String.concat ", " fixed_texts));
          let r = S.fresh st in
          S.line st (Printf.sprintf "  %s = icmp ne i8 %s, 0" r tmp);
          st.S.aliases <- (result.Mir.vid, r) :: st.S.aliases
      | _ ->
          assign st result sig_.ret
            (Printf.sprintf "call %s (%s) %s(%s)" ret_text params_text callee_op
               (String.concat ", " fixed_texts)));
      (* D-SYS-3: capture errno immediately after each extern "c" call. *)
      S.line st "  call void @__va_errno_capture()"

(* thread.spawn/join/detach/scope runtime (D-CON-1/D-CON-2): real OS
   threads via clone on Linux x86_64; join returns T | PanicError. *)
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
        | _ -> { Hir.params = []; ret = Hir.Ty_void; variadic = false }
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
        let off = ref 1024 in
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
      line "  %fn_slot = getelementptr i8, ptr %state, i64 2048";
      line "  %fn = load ptr, ptr %fn_slot";
      line "  %env_slot = getelementptr i8, ptr %state, i64 2056";
      line "  %env = load ptr, ptr %env_slot";
      let call_args =
        "ptr %env"
        :: List.mapi
             (fun i (ty, _, off) ->
               line
                 (Printf.sprintf
                    "  %%argp%d = getelementptr i8, ptr %%state, i64 %d" i off);
               line
                 (Printf.sprintf "  %%arg%d = load %s, ptr %%argp%d" i
                    (T.llvm_ty ctx ty) i);
               Printf.sprintf "%s %%arg%d" (T.llvm_ty ctx ty) i)
             arg_offsets
      in
      let params_text =
        String.concat ", "
          ("ptr" :: List.map (fun (_, t, _) -> T.llvm_ty ctx t) fn_ty.Hir.params)
      in
      (match fn_ty.Hir.ret with
      | Hir.Ty_void | Hir.Ty_never ->
          line
            (Printf.sprintf "  call void (%s) %%fn(%s)" params_text
               (String.concat ", " call_args))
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
      S.line st (Printf.sprintf "  %s = call ptr @__va_alloc(i64 8192)" state);
      let stack = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call ptr @__va_alloc(i64 1048576)" stack);
      let tls = S.fresh st in
      S.line st (Printf.sprintf "  %s = call ptr @__va_alloc(i64 131072)" tls);
      let stack_slot = gep_i8 st state 16 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" stack stack_slot);
      let tls_slot = gep_i8 st state 24 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" tls tls_slot);
      let fn_slot = gep_i8 st state 2048 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" fn_op fn_slot);
      let env_slot = gep_i8 st state 2056 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" env_op env_slot);
      List.iter
        (fun (ty, op, off) ->
          let slot = gep_i8 st state off in
          S.line st
            (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx ty) op slot))
        arg_offsets;
      (* Clone stack slots: tramp, state, tls_base, stack, tls. *)
      let stack_top = gep_i8 st stack (1048576 - 40) in
      let slot i = gep_i8 st stack_top (i * 8) in
      S.line st (Printf.sprintf "  store ptr @%s, ptr %s" tramp (slot 0));
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" state (slot 1));
      let tls_base = gep_i8 st tls 65536 in
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" tls_base (slot 2));
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" stack (slot 3));
      S.line st (Printf.sprintf "  store ptr %s, ptr %s" tls (slot 4));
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
      S.line st (Printf.sprintf "  store i32 1, ptr %s" state);
      let done_slot = gep_i8 st state 4 in
      S.line st (Printf.sprintf "  store i32 1, ptr %s" done_slot);
      S.line st (Printf.sprintf "  br label %%%s" ok_label);
      S.line st (ok_label ^ ":");
      st.S.cur_label <- ok_label;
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
        let stack_slot = gep_i8 st state 16 in
        let stack = S.fresh st in
        S.line st (Printf.sprintf "  %s = load ptr, ptr %s" stack stack_slot);
        let tls_slot = gep_i8 st state 24 in
        let tls = S.fresh st in
        S.line st (Printf.sprintf "  %s = load ptr, ptr %s" tls tls_slot);
        S.line st
          (Printf.sprintf "  call void @__va_free(ptr %s, i64 1048576)" stack);
        S.line st
          (Printf.sprintf "  call void @__va_free(ptr %s, i64 131072)" tls);
        S.line st
          (Printf.sprintf "  call void @__va_free(ptr %s, i64 8192)" state)
      in
      (if origin = "detach" then (
         S.line st (Printf.sprintf "  call void @__va_state_lock(ptr %s)" state);
         let done_slot = gep_i8 st state 4 in
         let done_v = S.fresh st in
         S.line st (Printf.sprintf "  %s = load i32, ptr %s" done_v done_slot);
         let detached_slot = gep_i8 st state 8 in
         S.line st (Printf.sprintf "  store i32 1, ptr %s" detached_slot);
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
         S.line st "  call void @__va_panic_print_exit()";
         S.line st (Printf.sprintf "  br label %%%s" cont_label);
         S.line st (free_label ^ ":");
         free_all ();
         S.line st (Printf.sprintf "  br label %%%s" cont_label);
         S.line st (cont_label ^ ":");
         st.S.cur_label <- cont_label;
         st.S.aliases <-
           (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases)
       else
         let done_slot = gep_i8 st state 4 in
         S.line st
           (Printf.sprintf "  call void @__va_futex_wait(ptr %s, i32 0)"
              done_slot);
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
         let agg1 = S.fresh st in
         S.line st
           (Printf.sprintf "  %s = insertvalue %s zeroinitializer, i32 %s, 0"
              agg1
              (T.llvm_ty ctx result.Mir.vty)
              panicked);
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
      let agg = S.operand st closure in
      let fn_op = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 0" fn_op agg);
      let env_op = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 1" env_op agg);
      (* Scope closure may take a scope/backdrop argument; pass env-sized
         zeroed backdrop value when it declares one parameter. *)
      let fn_ty =
        match closure.Mir.vty with
        | Hir.Ty_fn f -> f
        | _ -> { Hir.params = []; ret = Hir.Ty_void; variadic = false }
      in
      (match fn_ty.Hir.params with
      | [] ->
          S.line st (Printf.sprintf "  call void (ptr) %s(ptr %s)" fn_op env_op)
      | [ (_, pty, _) ] ->
          S.line st
            (Printf.sprintf "  call void (ptr, %s) %s(ptr %s, %s %s)"
               (T.llvm_ty ctx pty) fn_op env_op (T.llvm_ty ctx pty)
               (T.zero ctx pty))
      | params ->
          let tys =
            String.concat ", "
              ("ptr" :: List.map (fun (_, t, _) -> T.llvm_ty ctx t) params)
          in
          let vals =
            String.concat ", "
              (("ptr " ^ env_op)
              :: List.map
                   (fun (_, t, _) ->
                     Printf.sprintf "%s %s" (T.llvm_ty ctx t) (T.zero ctx t))
                   params)
          in
          S.line st (Printf.sprintf "  call void (%s) %s(%s)" tys fn_op vals));
      st.S.aliases <-
        (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases;
      true
  | _ -> false

let emit_call st (result : Mir.value) (callee : Mir.value)
    (args : Mir.value list) kind unwind =
  let ctx = st.S.env.ctx in
  let bits = T.ptr_bits ctx in
  let origin = List.assoc_opt callee.Mir.vid st.S.origins in
  let variant_path =
    match origin with
    | Some joined -> (
        let path = String.split_on_char '.' joined in
        match List.rev path with
        | variant :: enum_name :: _ ->
            let is_variant =
              List.exists
                (function
                  | Mir.Decl_enum (n, _, _, variants) ->
                      n = enum_name
                      && List.exists (fun v -> v.Hir.vname = variant) variants
                  | Mir.Decl_struct _ | Mir.Decl_alias _ -> false)
                ctx.T.decls
            in
            if is_variant then Some path else None
        | _ -> None)
    | None -> None
  in
  if
    match origin with
    | Some ("thread.spawn" | "thread.scope" | "join" | "detach") ->
        emit_thread_call st result (Option.get origin) args
    | Some _ | None -> false
  then ()
  else
    match variant_path with
    | Some path ->
        (* Enum variant constructor call: Shape.Circle(radius: x). *)
        let op =
          V.build_aggregate st result.Mir.vty (Mir.Agg_variant path) args
            (List.map (S.operand st) args)
        in
        st.S.aliases <- (result.Mir.vid, op) :: st.S.aliases
    | None -> (
        match origin with
        | Some (("panic" | "assert" | "debug_assert") as name) ->
            S.emit_panic_loc st;
            let fn_args = S.fn_name_args st in
            (match (name, args) with
            | "panic", [ msg ] ->
                let op = S.operand st msg in
                let p = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = extractvalue { ptr, i%d } %s, 0" p
                     bits op);
                let n = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = extractvalue { ptr, i%d } %s, 1" n
                     bits op);
                S.line st
                  (Printf.sprintf
                     "  call void @__va_panic_set(ptr %s, i%d %s, %s)" p bits n
                     fn_args)
            | ("assert" | "debug_assert"), cond :: rest ->
                let msg_op =
                  match rest with
                  | msg :: _ -> S.operand st msg
                  | [] -> "zeroinitializer"
                in
                let sym =
                  if name = "assert" then "__va_assert" else "__va_debug_assert"
                in
                S.line st
                  (Printf.sprintf "  call void @%s(i1 %s, { ptr, i%d } %s, %s)"
                     sym (S.operand st cond) bits msg_op fn_args)
            | _ -> ());
            st.S.aliases <-
              (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases;
            (* Panic/assert failure unwinds through cleanup like a call. *)
            let was_clear = S.fresh st in
            S.line st (Printf.sprintf "  %s = icmp eq i32 0, 0" was_clear);
            S.call_panic_check st was_clear unwind
        | Some _ | None ->
            let sig_ = signature_of callee result args in
            (* Function values are { fn, env } pairs (D-FUN-2). Direct
             and method calls ignore env; indirect calls pass it as
             the hidden first argument. *)
            let callee_agg = S.operand st callee in
            let callee_op = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 0" callee_op
                 callee_agg);
            let env_op = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 1" env_op
                 callee_agg);
            let is_extern =
              match kind with
              | Mir.Call_extern -> true
              | Mir.Call_direct | Mir.Call_indirect | Mir.Call_method -> false
            in
            let args, sig_ =
              match kind with
              | Mir.Call_method -> (
                  (* Receiver is args[0]; drop it when the resolved local fn
               does not take it. *)
                  let method_name =
                    match origin with Some n -> n | None -> ""
                  in
                  match List.assoc_opt method_name st.S.env.local_fns with
                  | Some fn
                    when List.length fn.Mir.fparams = List.length args - 1 ->
                      ( (match args with _ :: rest -> rest | [] -> []),
                        {
                          params = List.map (fun v -> v.Mir.vty) fn.Mir.fparams;
                          ret = fn.Mir.fret;
                          variadic = false;
                        } )
                  | Some fn ->
                      ( args,
                        {
                          params = List.map (fun v -> v.Mir.vty) fn.Mir.fparams;
                          ret = fn.Mir.fret;
                          variadic = false;
                        } )
                  | None -> (args, sig_))
              | Mir.Call_direct | Mir.Call_indirect | Mir.Call_extern ->
                  (args, sig_)
            in
            let args, sig_ =
              match kind with
              | Mir.Call_indirect ->
                  ( {
                      Mir.vid = -2;
                      vname = ".env";
                      vty = Hir.Ty_pointer Hir.Ty_void;
                      vspan = callee.Mir.vspan;
                      vprov = Mir.Prov_unknown;
                    }
                    :: args,
                    {
                      sig_ with
                      params = Hir.Ty_pointer Hir.Ty_void :: sig_.params;
                    } )
              | Mir.Call_direct | Mir.Call_method | Mir.Call_extern ->
                  (args, sig_)
            in
            if is_extern then emit_extern_call st result callee_op sig_ args
            else
              let arg_texts =
                List.mapi
                  (fun i (arg : Mir.value) ->
                    let op =
                      if arg.Mir.vid = -2 then env_op else S.operand st arg
                    in
                    match List.nth_opt sig_.params i with
                    | Some param_ty ->
                        let converted = V.convert st arg op param_ty in
                        Printf.sprintf "%s %s" (T.llvm_ty ctx param_ty)
                          converted
                    | None ->
                        Printf.sprintf "%s %s" (T.llvm_ty ctx arg.Mir.vty) op)
                  args
              in
              let arg_texts =
                if List.length args < List.length sig_.params then
                  arg_texts
                  @ List.filteri
                      (fun i _ -> i >= List.length args)
                      (List.map
                         (fun p ->
                           Printf.sprintf "%s %s" (T.llvm_ty ctx p)
                             (T.zero ctx p))
                         sig_.params)
                else arg_texts
              in
              let params_text =
                String.concat ", " (List.map (T.llvm_ty ctx) sig_.params)
                ^ if sig_.variadic then ", ..." else ""
              in
              let ret_ll = T.llvm_ty ctx sig_.ret in
              let was_clear = S.fresh st in
              if not is_extern then (
                let flag = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = load i32, ptr @__va_panic_flag" flag);
                S.line st
                  (Printf.sprintf "  %s = icmp eq i32 %s, 0" was_clear flag));
              let call_text =
                Printf.sprintf "call %s (%s) %s(%s)" ret_ll params_text
                  callee_op
                  (String.concat ", " arg_texts)
              in
              assign st result sig_.ret call_text;
              if not is_extern then S.call_panic_check st was_clear unwind)
