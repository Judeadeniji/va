open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value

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
          let fn_args = S.fn_name_args st in
          (match (name, args) with
          | "panic", [ msg ] ->
              let op = S.operand st msg in
              let p = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = extractvalue { ptr, i%d } %s, 0" p bits
                   op);
              let n = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = extractvalue { ptr, i%d } %s, 1" n bits
                   op);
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
                | Some fn when List.length fn.Mir.fparams = List.length args - 1
                  ->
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
            | Mir.Call_direct | Mir.Call_method | Mir.Call_extern -> (args, sig_)
          in
          let arg_texts =
            List.mapi
              (fun i (arg : Mir.value) ->
                let op =
                  if arg.Mir.vid = -2 then env_op else S.operand st arg
                in
                match List.nth_opt sig_.params i with
                | Some param_ty ->
                    let converted = V.convert st arg op param_ty in
                    Printf.sprintf "%s %s" (T.llvm_ty ctx param_ty) converted
                | None -> Printf.sprintf "%s %s" (T.llvm_ty ctx arg.Mir.vty) op)
              args
          in
          let arg_texts =
            if List.length args < List.length sig_.params then
              arg_texts
              @ List.filteri
                  (fun i _ -> i >= List.length args)
                  (List.map
                     (fun p ->
                       Printf.sprintf "%s %s" (T.llvm_ty ctx p) (T.zero ctx p))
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
            S.line st (Printf.sprintf "  %s = icmp eq i32 %s, 0" was_clear flag));
          let call_text =
            Printf.sprintf "call %s (%s) %s(%s)" ret_ll params_text callee_op
              (String.concat ", " arg_texts)
          in
          assign st result sig_.ret call_text;
          if not is_extern then S.call_panic_check st was_clear unwind)
