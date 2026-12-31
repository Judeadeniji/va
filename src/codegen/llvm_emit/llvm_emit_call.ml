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
  | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _
  | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_union _ | Hir.Ty_error_union _
  | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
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
  let slot = S.entry_alloca st (T.llvm_ty ctx ty) in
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
      S.line st "  call void @__va_errno_capture()";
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
      S.line st "  call void @__va_errno_capture()";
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
        | variant :: _ :: _ ->
            (* Origin joins the path with dots; a qualified enum decl
               name joins canonical path and name with a separator.
               Compare in joined form so same-name enums from
               different files stay distinct. *)
            let enum_joined =
              String.sub joined 0
                (String.length joined - String.length variant - 1)
            in
            let is_variant =
              List.exists
                (function
                  | Mir.Decl_enum (n, _, _, variants) ->
                      String.map (fun c -> if c = '\x00' then '.' else c) n
                      = enum_joined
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
    | Some "thread.scope_enter" ->
        S.line st "  call void @__va_scope_enter()";
        st.S.aliases <-
          (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases;
        true
    | Some "thread.scope_exit" ->
        S.line st "  call void @__va_scope_exit(ptr null)";
        st.S.aliases <-
          (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases;
        true
    | Some "os.errno" ->
        let r = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = call i32 @__va_captured_errno_value()" r);
        st.S.aliases <- (result.Mir.vid, r) :: st.S.aliases;
        true
    | Some ("thread.spawn" | "thread.scope" | "join" | "detach") ->
        Llvm_emit_call_thread.emit_thread_call st result (Option.get origin)
          args
    | Some
        ( "backdrop.root" | "child" | "is_done" | "check" | "cancel" | "close"
        | "clone" | "backdrop" | "with_deadline" | "with_timeout" )
      when match args with
           | recv :: _ ->
               recv.Mir.vty = Hir.Ty_named [ "backdrop"; "Backdrop" ]
               || recv.Mir.vty = Hir.Ty_named [ "backdrop"; "CancelSource" ]
               || recv.Mir.vty = Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ]
           | [] -> true ->
        (* Surface-table backdrop methods (no loaded package). The
           real package defines these as ordinary functions, and
           [backdrop.with_cancel(alloc)] is always an ordinary call:
           the node storage comes from the caller's allocator, so
           there is no compiler shortcut for it. *)
        let name = Option.get origin in
        let node_of recv =
          let op = S.operand st recv in
          let r = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 0" r op);
          r
        in
        let wrap node =
          let a = S.fresh st in
          S.line st
            (Printf.sprintf
               "  %s = insertvalue { ptr, ptr } zeroinitializer, ptr %s, 0" a
               node);
          a
        in
        (match name with
        | "backdrop.root" ->
            st.S.aliases <- (result.Mir.vid, "zeroinitializer") :: st.S.aliases
        | "clone" -> (
            match args with
            | recv :: _ ->
                let node = node_of recv in
                S.line st
                  (Printf.sprintf "  call void @__va_backdrop_retain(ptr %s)"
                     node);
                st.S.aliases <- (result.Mir.vid, wrap node) :: st.S.aliases
            | [] ->
                st.S.aliases <-
                  (result.Mir.vid, "zeroinitializer") :: st.S.aliases)
        | "backdrop" -> (
            match args with
            | recv :: _ ->
                let node = node_of recv in
                st.S.aliases <- (result.Mir.vid, wrap node) :: st.S.aliases
            | [] ->
                st.S.aliases <-
                  (result.Mir.vid, "zeroinitializer") :: st.S.aliases)
        | "child" | "with_deadline" | "with_timeout" -> (
            match args with
            | recv :: rest ->
                let parent = node_of recv in
                let deadline =
                  match rest with
                  | d :: _ ->
                      if name = "with_timeout" then (
                        let now = S.fresh st in
                        S.line st
                          (Printf.sprintf "  %s = call i64 @__va_now_ns()" now);
                        let sum = S.fresh st in
                        S.line st
                          (Printf.sprintf "  %s = add i64 %s, %s" sum now
                             (S.operand st d));
                        sum)
                      else S.operand st d
                  | [] -> "0"
                in
                let node = S.fresh st in
                S.line st
                  (Printf.sprintf
                     "  %s = call ptr @__va_backdrop_new(ptr %s, i64 %s)" node
                     parent deadline);
                st.S.aliases <- (result.Mir.vid, wrap node) :: st.S.aliases
            | [] ->
                st.S.aliases <-
                  (result.Mir.vid, "zeroinitializer") :: st.S.aliases)
        | "is_done" -> (
            match args with
            | recv :: _ ->
                let node = node_of recv in
                let r = S.fresh st in
                S.line st
                  (Printf.sprintf
                     "  %s = call i1 @__va_backdrop_is_done(ptr %s)" r node);
                st.S.aliases <- (result.Mir.vid, r) :: st.S.aliases
            | [] -> st.S.aliases <- (result.Mir.vid, "0") :: st.S.aliases)
        | "check" -> (
            match args with
            | recv :: _ ->
                let node = node_of recv in
                (* Tag: 0 ok, 1 canceled, 2 deadline exceeded. *)
                let kind = S.fresh st in
                S.line st
                  (Printf.sprintf
                     "  %s = call i32 @__va_backdrop_done_kind(ptr %s)" kind
                     node);
                (* kind 1/2 is variant 0/1 of BackdropError; the
                   union tag is the global base + kind. *)
                let base =
                  T.error_tag_base ctx
                    (Mir.decl_key [ "backdrop"; "BackdropError" ])
                in
                let tag = S.fresh st in
                S.line st (Printf.sprintf "  %s = add i32 %s, %d" tag kind base);
                let ty = T.llvm_ty ctx result.Mir.vty in
                let a = S.fresh st in
                S.line st
                  (Printf.sprintf
                     "  %s = insertvalue %s zeroinitializer, i32 %s, 0" a ty tag);
                st.S.aliases <- (result.Mir.vid, a) :: st.S.aliases
            | [] ->
                st.S.aliases <-
                  (result.Mir.vid, "zeroinitializer") :: st.S.aliases)
        | "cancel" | "close" -> (
            match args with
            | recv :: _ ->
                let node = node_of recv in
                (* OwnedBackdrop.close() releases one reference and
                   only the final release cancels; CancelSource
                   close() cancels immediately. *)
                let entry =
                  if name = "cancel" then "cancel"
                  else if
                    recv.Mir.vty = Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ]
                  then "release"
                  else "close"
                in
                S.line st
                  (Printf.sprintf "  call void @__va_backdrop_%s(ptr %s)" entry
                     node);
                st.S.aliases <-
                  (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases
            | [] ->
                st.S.aliases <-
                  (result.Mir.vid, T.zero ctx result.Mir.vty) :: st.S.aliases)
        | _ -> ());
        true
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
            (* Panic/assert failure unwinds through cleanup like a call.
               In defer/unwind code the flag may already be set and a
               passing assert must not re-trigger unwinding, so load
               the before state before setting it. *)
            let was_clear =
              if S.flag_may_be_set st then (
                let flag = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = load i32, ptr @__va_panic_flag" flag);
                let was_clear = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = icmp eq i32 %s, 0" was_clear flag);
                Some was_clear)
              else None
            in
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
            S.call_panic_check st was_clear unwind
        | Some _ | None ->
            let sig_ = signature_of callee result args in
            (* Function values are { fn, env } pairs (D-FUN-2). Direct
             and method calls ignore env; indirect calls pass it as
             the hidden first argument. A statically known callee is
             called by symbol so the optimizer can inline it instead
             of chasing the fat pointer. *)
            let direct_symbol =
              match kind with
              | Mir.Call_direct | Mir.Call_method | Mir.Call_extern ->
                  List.assoc_opt callee.Mir.vid st.S.direct
              | Mir.Call_indirect -> None
            in
            let callee_op, env_op =
              match direct_symbol with
              | Some symbol -> ("@" ^ symbol, "null")
              | None ->
                  let callee_agg = S.operand st callee in
                  let callee_op = S.fresh st in
                  S.line st
                    (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 0"
                       callee_op callee_agg);
                  let env_op = S.fresh st in
                  S.line st
                    (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 1"
                       env_op callee_agg);
                  (callee_op, env_op)
            in
            (* A callee that cannot set the panic flag, even through
               its own calls, needs no flag check around the call. *)
            let callee_no_panic =
              (not st.S.env.sanitize_access)
              && (not st.S.env.sanitize_thread)
              &&
              match (kind, origin) with
              | (Mir.Call_direct | Mir.Call_method), Some joined -> (
                  match
                    S.resolve_local_name st.S.env.local_fns
                      (String.split_on_char '.' joined)
                  with
                  | Some name -> not (List.mem name st.S.env.can_panic)
                  | None -> false)
              | ( ( Mir.Call_direct | Mir.Call_method | Mir.Call_indirect
                  | Mir.Call_extern ),
                  _ ) ->
                  false
            in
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
              (* Internal convention: large aggregates travel as a
                 pointer to a caller-owned copy (noalias readonly),
                 large results through a caller slot (noalias sret,
                 first argument). Arguments are already SSA values
                 snapshotted at evaluation, so storing each into its
                 own copy slot here preserves call-time values even
                 when a later argument or the callee writes the
                 source. *)
              let copy_slots = ref [] in
              (* Copy elision: a large argument loaded from a
                 non-escaping slot, or produced into a caller result
                 slot as a temporary, already lives in private memory
                 no writer can reach during the call, so pass that
                 memory instead of copying it again. The same source
                 passed twice elides at most once: two [noalias]
                 parameters must not denote the same memory, so later
                 occurrences copy. Debug and sanitizer builds keep
                 the copy. *)
              let elision_ok =
                (match ctx.T.target.Va_base.Target.optimize with
                  | Va_base.Target.Debug -> false
                  | Va_base.Target.Release_safe | Va_base.Target.Release_fast
                  | Va_base.Target.Release_small ->
                      true)
                && (not st.S.env.sanitize_access)
                && not st.S.env.sanitize_thread
              in
              let elided_ptrs = ref [] in
              (* Two-word split applies to VA definitions and function
                 values. A callee that is only an extern declaration
                 (runtime or host helper) keeps the aggregate
                 descriptor its declaration spells. *)
              let split_ok =
                match origin with
                | Some joined -> (
                    match
                      S.resolve_local_name st.S.env.local_fns
                        (String.split_on_char '.' joined)
                    with
                    | Some name -> (
                        match List.assoc_opt name st.S.env.local_fns with
                        | Some fn ->
                            not (fn.Mir.fextern <> None && not fn.Mir.fhas_body)
                        | None -> true)
                    | None -> true)
                | None -> true
              in
              let arg_texts =
                List.concat_map
                  (fun (i, (arg : Mir.value)) ->
                    let op =
                      if arg.Mir.vid = -2 then env_op else S.operand st arg
                    in
                    match List.nth_opt sig_.params i with
                    | Some param_ty when Abi.is_large_internal ctx param_ty -> (
                        match
                          if elision_ok then
                            List.assoc_opt arg.Mir.vid st.S.elide_origins
                          else None
                        with
                        | Some ptr
                          when T.llvm_ty ctx arg.Mir.vty
                               = T.llvm_ty ctx param_ty
                               && not (List.mem ptr !elided_ptrs) ->
                            elided_ptrs := ptr :: !elided_ptrs;
                            [ Printf.sprintf "ptr noalias readonly %s" ptr ]
                        | Some _ | None ->
                            let converted = V.convert st arg op param_ty in
                            let slot = abi_store_agg st param_ty converted in
                            copy_slots :=
                              (slot, fst (T.size_align ctx param_ty))
                              :: !copy_slots;
                            [ Printf.sprintf "ptr noalias readonly %s" slot ])
                    | Some param_ty when split_ok && Abi.is_two_word param_ty ->
                        let converted = V.convert st arg op param_ty in
                        let ll = T.llvm_ty ctx param_ty in
                        let bits = T.ptr_bits ctx in
                        let p = S.fresh st in
                        S.line st
                          (Printf.sprintf "  %s = extractvalue %s %s, 0" p ll
                             converted);
                        let n = S.fresh st in
                        S.line st
                          (Printf.sprintf "  %s = extractvalue %s %s, 1" n ll
                             converted);
                        [
                          Printf.sprintf "ptr %s" p;
                          Printf.sprintf "i%d %s" bits n;
                        ]
                    | Some param_ty ->
                        let converted = V.convert st arg op param_ty in
                        [
                          Printf.sprintf "%s %s" (T.llvm_ty ctx param_ty)
                            converted;
                        ]
                    | None ->
                        [
                          Printf.sprintf "%s %s" (T.llvm_ty ctx arg.Mir.vty) op;
                        ])
                  (List.mapi (fun i arg -> (i, arg)) args)
              in
              let arg_texts =
                if List.length args < List.length sig_.params then
                  arg_texts
                  @ List.concat_map
                      (fun (i, p) ->
                        if i < List.length args then []
                        else if Abi.is_large_internal ctx p then (
                          let slot = abi_store_agg st p (T.zero ctx p) in
                          copy_slots :=
                            (slot, fst (T.size_align ctx p)) :: !copy_slots;
                          [ Printf.sprintf "ptr noalias readonly %s" slot ])
                        else if split_ok && Abi.is_two_word p then
                          [
                            "ptr null"; Printf.sprintf "i%d 0" (T.ptr_bits ctx);
                          ]
                        else
                          [
                            Printf.sprintf "%s %s" (T.llvm_ty ctx p)
                              (T.zero ctx p);
                          ])
                      (List.mapi (fun i p -> (i, p)) sig_.params)
                else arg_texts
              in
              let large_ret = Abi.is_large_internal ctx sig_.ret in
              let params_text =
                (if split_ok then
                   Abi.internal_params_text ctx sig_.params sig_.ret
                 else
                   String.concat ", "
                     ((if Abi.is_large_internal ctx sig_.ret then [ "ptr" ]
                       else [])
                     @ List.map (Abi.internal_param_ty ctx) sig_.params))
                ^ if sig_.variadic then ", ..." else ""
              in
              let ret_ll = Abi.internal_ret_ty ctx sig_.ret in
              (* Before-call flag load only where the flag may already
                 be set (defer/unwind code and its callees); elsewhere
                 it is clear on entry and the after-call load decides. *)
              let was_clear =
                if
                  (not is_extern) && (not callee_no_panic)
                  && S.flag_may_be_set st
                then (
                  let flag = S.fresh st in
                  S.line st
                    (Printf.sprintf "  %s = load i32, ptr @__va_panic_flag" flag);
                  let was_clear = S.fresh st in
                  S.line st
                    (Printf.sprintf "  %s = icmp eq i32 %s, 0" was_clear flag);
                  Some was_clear)
                else None
              in
              if large_ret then (
                let slot = S.entry_alloca st (T.llvm_ty ctx sig_.ret) in
                S.line st
                  (Printf.sprintf
                     "  call void (%s) %s(ptr noalias sret(%s) %s%s)"
                     params_text callee_op (T.llvm_ty ctx sig_.ret) slot
                     (if arg_texts = [] then ""
                      else ", " ^ String.concat ", " arg_texts));
                let r = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = load %s, ptr %s" r
                     (T.llvm_ty ctx sig_.ret) slot);
                let converted =
                  V.convert st
                    { result with Mir.vty = sig_.ret }
                    r result.Mir.vty
                in
                copy_slots :=
                  (slot, fst (T.size_align ctx sig_.ret)) :: !copy_slots;
                (* A large result temporary already lives in this
                   private slot; a later call may pass it on without
                   copying (see elision above). Only when the value
                   was not converted on the way out. *)
                if T.llvm_ty ctx sig_.ret = T.llvm_ty ctx result.Mir.vty then
                  st.S.elide_origins <-
                    (result.Mir.vid, slot) :: st.S.elide_origins;
                st.S.aliases <- (result.Mir.vid, converted) :: st.S.aliases;
                (* A panic inside the callee unwinds through this
                   caller exactly as for a scalar result: without the
                   flag check the caller kept running on the zero
                   result the unwind path stored through sret. *)
                if (not is_extern) && not callee_no_panic then
                  S.call_panic_check st was_clear unwind)
              else
                let call_text =
                  Printf.sprintf "call %s (%s) %s(%s)" ret_ll params_text
                    callee_op
                    (String.concat ", " arg_texts)
                in
                assign st result sig_.ret call_text;
                List.iter
                  (fun (slot, size) ->
                    S.line st
                      (Printf.sprintf
                         "  call void @llvm.lifetime.end.p0(i64 %d, ptr %s)"
                         size slot))
                  !copy_slots;
                if (not is_extern) && not callee_no_panic then
                  S.call_panic_check st was_clear unwind)
