open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value
module C = Llvm_emit_call
module Ops = Llvm_emit_ops
module Ast = Va_syntax.Ast

let result_name (v : Mir.value) = "%v" ^ string_of_int v.Mir.vid
let assign = Ops.assign
let assign_typed = Ops.assign_typed

let slot_name (s : Mir.slot) =
  "%slot." ^ T.sanitize s.Mir.sname ^ "." ^ string_of_int s.Mir.sid

let elem_ty = function
  | Hir.Ty_slice (elem, _) -> elem
  | Hir.Ty_array (_, elem) -> elem
  | Hir.Ty_vec (elem, _) -> elem
  | Hir.Ty_pointer elem -> elem
  | Hir.Ty_many_pointer elem -> elem
  | Hir.Ty_sentinel_pointer (_, elem) -> elem
  | Hir.Ty_str -> Hir.Ty_int Hir.U8
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_tuple _
  | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _
  | Hir.Ty_error_union _ | Hir.Ty_error | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      Hir.Ty_int Hir.U8

let base_ptr st (base : Mir.value) =
  let op = S.operand st base in
  match base.Mir.vty with
  | Hir.Ty_slice _ | Hir.Ty_str ->
      let r = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" r
           (T.llvm_ty st.S.env.ctx base.Mir.vty)
           op);
      r
  | Hir.Ty_array _ ->
      let slot = S.fresh st in
      let ll = T.llvm_ty st.S.env.ctx base.Mir.vty in
      S.line st (Printf.sprintf "  %s = alloca %s" slot ll);
      S.line st (Printf.sprintf "  store %s %s, ptr %s" ll op slot);
      slot
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_named _ | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_vec _
  | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _
  | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      op

let san_check st ptr_op ty =
  if st.S.env.sanitize_access then
    let size =
      match ty with
      | Hir.Ty_bool -> 1
      | Hir.Ty_int Hir.I8 | Hir.Ty_int Hir.U8 | Hir.Ty_char -> 1
      | Hir.Ty_int Hir.I16 | Hir.Ty_int Hir.U16 -> 2
      | Hir.Ty_int Hir.I32 | Hir.Ty_int Hir.U32 | Hir.Ty_float _ -> 4
      | _ -> 8
    in
    S.line st
      (Printf.sprintf "  call void @__va_san_check(ptr %s, i64 %d)" ptr_op size)

let tsan_check st ptr_op is_write =
  if st.S.env.sanitize_thread then
    S.line st
      (Printf.sprintf "  call void @__va_tsan_access(ptr %s, i32 %d)" ptr_op
         (if is_write then 1 else 0))

let emit_instr st (instr : Mir.instr) =
  st.S.cur_span <- instr.Mir.ispan;
  let ctx = st.S.env.ctx in
  let bits = T.ptr_bits ctx in
  let result = instr.Mir.iresult in
  let unwind = instr.Mir.iunwind in
  match instr.Mir.idesc with
  | Mir.Const (kind, text) -> (
      match result with
      | Some r -> assign st result (V.const_operand st r kind text)
      | None -> ())
  | Mir.Null -> (
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())
  | Mir.Zero ty -> assign st result (T.zero ctx ty)
  | Mir.Alloca slot -> assign st result (slot_name slot)
  | Mir.Addr_of slot -> assign st result (slot_name slot)
  | Mir.Load slot ->
      (match result with
      | Some r when not (List.mem slot.Mir.sid st.S.escaped_slots) ->
          st.S.elide_origins <-
            (r.Mir.vid, slot_name slot) :: st.S.elide_origins
      | Some _ | None -> ());
      assign_typed st result
        (Printf.sprintf "load %s, ptr %s"
           (T.llvm_ty ctx slot.Mir.sty)
           (slot_name slot))
  | Mir.Store (slot, v) ->
      let op = V.convert st v (S.operand st v) slot.Mir.sty in
      S.emit_store st slot.Mir.sty op (slot_name slot)
  | Mir.Load_ptr p -> (
      (match result with
      | Some r -> san_check st (S.operand st p) r.Mir.vty
      | None -> ());
      tsan_check st (S.operand st p) false;
      match result with
      | Some r when not (T.is_void r.Mir.vty) ->
          assign_typed st result
            (Printf.sprintf "load %s, ptr %s" (T.llvm_ty ctx r.Mir.vty)
               (S.operand st p))
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())
  | Mir.Store_ptr (p, v) ->
      san_check st (S.operand st p) v.Mir.vty;
      tsan_check st (S.operand st p) true;
      S.emit_store st v.Mir.vty (S.operand st v) (S.operand st p)
  | Mir.Field_addr (base, field) -> (
      let pointee = elem_ty base.Mir.vty in
      match T.field_index ctx pointee field with
      | Some idx ->
          assign_typed st result
            (Printf.sprintf "getelementptr %s, ptr %s, i64 0, i32 %d"
               (T.llvm_ty ctx pointee) (S.operand st base) idx)
      | None ->
          (* Enum payload / optional / error payload address. *)
          let payload = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 1"
               payload (T.llvm_ty ctx pointee) (S.operand st base));
          assign st result payload)
  | Mir.Index_addr (base, index) ->
      let elem =
        match result with
        | Some r -> elem_ty r.Mir.vty
        | None -> elem_ty base.Mir.vty
      in
      let ptr = base_ptr st base in
      let idx =
        V.convert st index (S.operand st index) (Hir.Ty_int Hir.Isize)
      in
      assign_typed st result
        (Printf.sprintf "getelementptr %s, ptr %s, i%d %s" (T.llvm_ty ctx elem)
           ptr (T.ptr_bits ctx) idx)
  | Mir.Binary (op, a, b, checked) -> Ops.binary st result op a b checked unwind
  | Mir.Unary (op, a) -> (
      let ll = T.llvm_ty ctx a.Mir.vty in
      let aop = S.operand st a in
      match op with
      | Ast.Neg ->
          if T.is_float a.Mir.vty then
            assign_typed st result (Printf.sprintf "fneg %s %s" ll aop)
          else if T.is_signed_int a.Mir.vty then (
            (* Checked negation: INT_MIN traps (D-SAF-2). *)
            let lane_ty =
              match a.Mir.vty with
              | Hir.Ty_vec (lane, _) -> lane
              | _ -> a.Mir.vty
            in
            let bits_n = Option.value (T.int_bits ctx lane_ty) ~default:64 in
            let min_v =
              if bits_n >= 64 then "-9223372036854775808"
              else string_of_int (-(1 lsl (bits_n - 1)))
            in
            let min_const =
              match a.Mir.vty with
              | Hir.Ty_vec (lane, n) ->
                  "<"
                  ^ String.concat ", "
                      (List.init n (fun _ -> T.llvm_ty ctx lane ^ " " ^ min_v))
                  ^ ">"
              | _ -> min_v
            in
            let bad = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = icmp eq %s %s, %s" bad ll aop min_const);
            let bad =
              match a.Mir.vty with
              | Hir.Ty_vec (_, n) ->
                  let r = S.fresh st in
                  S.line st
                    (Printf.sprintf
                       "  %s = call i1 @llvm.vector.reduce.or.v%di1(<%d x i1> \
                        %s)"
                       r n n bad);
                  r
              | _ -> bad
            in
            S.branch_on st bad unwind "integer overflow";
            assign_typed st result
              (Printf.sprintf "sub %s %s, %s" ll
                 (match a.Mir.vty with
                 | Hir.Ty_vec _ -> "zeroinitializer"
                 | _ -> "0")
                 aop))
          else
            assign_typed st result
              (Printf.sprintf "sub %s %s, %s" ll
                 (match a.Mir.vty with
                 | Hir.Ty_vec _ -> "zeroinitializer"
                 | _ -> "0")
                 aop)
      | Ast.Not | Ast.Bit_not ->
          let ones =
            match a.Mir.vty with
            | Hir.Ty_vec (lane, n) ->
                "<"
                ^ String.concat ", "
                    (List.init n (fun _ ->
                         T.llvm_ty ctx lane
                         ^ if lane = Hir.Ty_bool then " true" else " -1"))
                ^ ">"
            | _ -> "-1"
          in
          assign_typed st result (Printf.sprintf "xor %s %s, %s" ll aop ones)
      | Ast.Addr | Ast.Deref -> assign st result aop)
  | Mir.Call (callee, args, kind) -> (
      match result with
      | Some r -> C.emit_call st r callee args kind unwind
      | None ->
          let dummy =
            {
              Mir.vid = -1;
              vname = "";
              vty = Hir.Ty_void;
              vspan = Va_base.Span.dummy;
              vprov = Mir.Prov_unknown;
            }
          in
          C.emit_call st dummy callee args kind unwind)
  | Mir.Intrinsic (name, ty_arg, field, args) ->
      Ops.intrinsic st result name ty_arg field args unwind
  | Mir.Convert (v, target) ->
      (match (result, List.assoc_opt v.Mir.vid st.S.elide_origins) with
      | Some r, Some ptr when T.llvm_ty ctx v.Mir.vty = T.llvm_ty ctx target ->
          st.S.elide_origins <- (r.Mir.vid, ptr) :: st.S.elide_origins
      | Some _, Some _ | Some _, None | None, Some _ | None, None -> ());
      assign st result
        (if T.is_float v.Mir.vty && T.int_bits ctx target <> None then
           V.convert_checked_int st v (S.operand st v) target unwind
         else V.convert st v (S.operand st v) target)
  | Mir.Aggregate (kind, values) -> (
      match result with
      | Some r ->
          (match kind with
          | Mir.Agg_variant path ->
              let name = match List.rev path with n :: _ -> n | [] -> "" in
              if
                List.length path = 1
                && List.mem name [ "panic"; "assert"; "debug_assert" ]
              then st.S.origins <- (r.Mir.vid, name) :: st.S.origins
          | Mir.Agg_tuple | Mir.Agg_array | Mir.Agg_record _ -> ());
          if List.mem_assoc r.Mir.vid st.S.origins then
            assign st result (T.zero ctx r.Mir.vty)
          else
            assign st result
              (V.build_aggregate st r.Mir.vty kind values
                 (List.map (S.operand st) values))
      | None -> ())
  | Mir.Extract (base, field) -> (
      match result with
      | Some r ->
          assign st result
            (V.extract st base (S.operand st base) field r.Mir.vty)
      | None -> ())
  | Mir.Make_optional inner -> (
      match (result, inner) with
      | Some r, Some v when T.is_niche_optional ctx r.Mir.vty ->
          assign st result (V.convert st v (S.operand st v) r.Mir.vty)
      | Some r, Some v -> (
          let agg = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = insertvalue %s zeroinitializer, i1 true, 0"
               agg (T.llvm_ty ctx r.Mir.vty));
          match v.Mir.vty with
          | Hir.Ty_void | Hir.Ty_never ->
              assign_typed st result
                (Printf.sprintf "insertvalue %s %s, i8 0, 1"
                   (T.llvm_ty ctx r.Mir.vty) agg)
          | _ ->
              assign_typed st result
                (Printf.sprintf "insertvalue %s %s, %s %s, 1"
                   (T.llvm_ty ctx r.Mir.vty) agg (T.llvm_ty ctx v.Mir.vty)
                   (S.operand st v)))
      | Some r, None -> assign st result (T.zero ctx r.Mir.vty)
      | None, _ -> ())
  | Mir.Make_error_union (v, is_error) -> (
      match result with
      | Some r -> (
          if is_error then
            let converted = V.convert st v (S.operand st v) r.Mir.vty in
            assign st result converted
          else
            let payload =
              match r.Mir.vty with
              | Hir.Ty_error_union (p, _) -> p
              | _ -> v.Mir.vty
            in
            let op = V.convert st v (S.operand st v) payload in
            match payload with
            | Hir.Ty_void | Hir.Ty_never ->
                assign_typed st result
                  (Printf.sprintf "insertvalue %s zeroinitializer, i8 0, 1"
                     (T.llvm_ty ctx r.Mir.vty))
            | _ ->
                assign_typed st result
                  (Printf.sprintf "insertvalue %s zeroinitializer, %s %s, 1"
                     (T.llvm_ty ctx r.Mir.vty) (T.llvm_ty ctx payload) op))
      | None -> ())
  | Mir.Is_error v ->
      let tag = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" tag
           (T.llvm_ty ctx v.Mir.vty) (S.operand st v));
      assign_typed st result (Printf.sprintf "icmp ne i32 %s, 0" tag)
  | Mir.Unwrap_error v ->
      assign_typed st result
        (Printf.sprintf "extractvalue %s %s, 1" (T.llvm_ty ctx v.Mir.vty)
           (S.operand st v))
  | Mir.Unwrap_optional v ->
      if T.is_niche_optional ctx v.Mir.vty then (
        let absent = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = icmp eq ptr %s, null" absent (S.operand st v));
        S.branch_on st absent unwind "unwrap of null optional";
        assign st result (S.operand st v))
      else
        let present = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = extractvalue %s %s, 0" present
             (T.llvm_ty ctx v.Mir.vty) (S.operand st v));
        let absent = S.fresh st in
        S.line st (Printf.sprintf "  %s = xor i1 %s, true" absent present);
        S.branch_on st absent unwind "unwrap of null optional";
        assign_typed st result
          (Printf.sprintf "extractvalue %s %s, 1" (T.llvm_ty ctx v.Mir.vty)
             (S.operand st v))
  | Mir.Is_null v -> (
      match v.Mir.vty with
      | Hir.Ty_optional _ when T.is_niche_optional ctx v.Mir.vty ->
          assign_typed st result
            (Printf.sprintf "icmp eq ptr %s, null" (S.operand st v))
      | Hir.Ty_optional _ ->
          let present = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = extractvalue %s %s, 0" present
               (T.llvm_ty ctx v.Mir.vty) (S.operand st v));
          assign_typed st result (Printf.sprintf "xor i1 %s, true" present)
      | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
      | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_pointer _
      | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
      | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
      | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
      | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
      | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
          assign_typed st result
            (Printf.sprintf "icmp eq ptr %s, null" (S.operand st v)))
  | Mir.Make_slice (base, start, len) -> (
      match result with
      | Some r ->
          let elem = elem_ty r.Mir.vty in
          let ptr =
            match base.Mir.vty with
            | (Hir.Ty_array _ | Hir.Ty_vec _)
              when String.starts_with ~prefix:"init." st.S.fn.Mir.fname ->
                st.S.env.S.tramp_counter <- st.S.env.S.tramp_counter + 1;
                let gname =
                  Printf.sprintf "__va_slice_backing_%d"
                    st.S.env.S.tramp_counter
                in
                Buffer.add_string st.S.env.S.pending_defs
                  (Printf.sprintf "@%s = internal global %s zeroinitializer\n"
                     gname
                     (T.llvm_ty ctx base.Mir.vty));
                S.line st
                  (Printf.sprintf "  store %s %s, ptr @%s"
                     (T.llvm_ty ctx base.Mir.vty)
                     (S.operand st base) gname);
                "@" ^ gname
            | _ -> base_ptr st base
          in
          let start_op =
            V.convert st start (S.operand st start) (Hir.Ty_int Hir.Isize)
          in
          let start_ptr = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = getelementptr %s, ptr %s, i%d %s" start_ptr
               (T.llvm_ty ctx elem) ptr (T.ptr_bits ctx) start_op);
          let len_op =
            V.convert st len (S.operand st len) (Hir.Ty_int Hir.Usize)
          in
          let agg = S.fresh st in
          S.line st
            (Printf.sprintf
               "  %s = insertvalue { ptr, i%d } zeroinitializer, ptr %s, 0" agg
               bits start_ptr);
          ignore r;
          assign_typed st result
            (Printf.sprintf "insertvalue { ptr, i%d } %s, i%d %s, 1" bits agg
               bits len_op)
      | None -> ())
  | Mir.Slice_len v ->
      assign_typed st result
        (Printf.sprintf "extractvalue %s %s, 1" (T.llvm_ty ctx v.Mir.vty)
           (S.operand st v))
  | Mir.Bounds_check (index, len) -> (
      let idx =
        V.convert st index (S.operand st index) (Hir.Ty_int Hir.Usize)
      in
      let len_op = V.convert st len (S.operand st len) (Hir.Ty_int Hir.Usize) in
      let bad = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = icmp uge i%d %s, %s" bad bits idx len_op);
      S.branch_on st bad unwind "index out of bounds";
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())
  | Mir.Utf8_boundary_check (base, index, len) -> (
      let idx =
        V.convert st index (S.operand st index) (Hir.Ty_int Hir.Usize)
      in
      let len_op = V.convert st len (S.operand st len) (Hir.Ty_int Hir.Usize) in
      let ptr = base_ptr st base in
      let empty = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq i%d %s, 0" empty bits len_op);
      let at_end = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = icmp eq i%d %s, %s" at_end bits idx len_op);
      let safe_idx = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i%d 0, i%d %s" safe_idx at_end
           bits bits idx);
      let scratch = S.fresh st in
      S.line st (Printf.sprintf "  %s = alloca i8" scratch);
      S.line st (Printf.sprintf "  store i8 0, ptr %s" scratch);
      let safe_ptr = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, ptr %s, ptr %s" safe_ptr empty
           scratch ptr);
      let byte_ptr = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = getelementptr i8, ptr %s, i%d %s" byte_ptr
           safe_ptr bits safe_idx);
      let byte = S.fresh st in
      S.line st (Printf.sprintf "  %s = load i8, ptr %s" byte byte_ptr);
      let masked = S.fresh st in
      S.line st (Printf.sprintf "  %s = and i8 %s, -64" masked byte);
      let continuation = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = icmp eq i8 %s, -128" continuation masked);
      let inside = S.fresh st in
      S.line st (Printf.sprintf "  %s = xor i1 %s, true" inside at_end);
      let bad = S.fresh st in
      S.line st (Printf.sprintf "  %s = and i1 %s, %s" bad inside continuation);
      S.branch_on st bad unwind "string slice splits a UTF-8 character";
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())
  | Mir.Make_range (lo, hi, _inclusive) -> (
      match result with
      | Some r ->
          let ll = T.llvm_ty ctx r.Mir.vty in
          let agg = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = insertvalue %s zeroinitializer, %s %s, 0"
               agg ll (T.llvm_ty ctx lo.Mir.vty) (S.operand st lo));
          assign_typed st result
            (Printf.sprintf "insertvalue %s %s, %s %s, 1" ll agg
               (T.llvm_ty ctx hi.Mir.vty) (S.operand st hi))
      | None -> ())
  | Mir.Closure (name, captures) -> (
      match result with
      | Some r ->
          let env_ty =
            Hir.Ty_record
              (List.map
                 (fun (v : Mir.value) -> (v.Mir.vname, v.Mir.vty, false))
                 captures)
          in
          let env_ll = T.llvm_ty ctx env_ty in
          let env = S.fresh st in
          S.line st (Printf.sprintf "  %s = alloca %s" env env_ll);
          List.iteri
            (fun i (v : Mir.value) ->
              let addr = S.fresh st in
              S.line st
                (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 %d"
                   addr env_ll env i);
              S.line st
                (Printf.sprintf "  store %s %s, ptr %s"
                   (T.llvm_ty ctx v.Mir.vty) (S.operand st v) addr))
            captures;
          let agg = S.fresh st in
          S.line st
            (Printf.sprintf
               "  %s = insertvalue { ptr, ptr } zeroinitializer, ptr @%s, 0" agg
               (T.fn_symbol_ctx st.S.env.S.ctx name));
          assign_typed st result
            (Printf.sprintf "insertvalue { ptr, ptr } %s, ptr %s, 1" agg env);
          ignore r
      | None -> ())
  | Mir.Asm (template, operands, clobbers) -> (
      (* {0} placeholders become LLVM $0, outputs first then inputs.
         Outputs are tied read-write operands: each output is an "=r"
         result plus a tied input carrying its initial value, so
         `add {0}, {1}` reads and writes {0}. Intel syntax on x86
         via inteldialect (D-SYS-2). *)
      let template =
        let buf = Buffer.create (String.length template) in
        let i = ref 0 in
        while !i < String.length template do
          if template.[!i] = '{' then (
            let j = ref (!i + 1) in
            while
              !j < String.length template
              && template.[!j] >= '0'
              && template.[!j] <= '9'
            do
              incr j
            done;
            if !j > !i + 1 && !j < String.length template && template.[!j] = '}'
            then (
              Buffer.add_char buf '$';
              Buffer.add_string buf (String.sub template (!i + 1) (!j - !i - 1));
              i := !j + 1)
            else (
              Buffer.add_char buf template.[!i];
              incr i))
          else (
            Buffer.add_char buf template.[!i];
            incr i)
        done;
        Buffer.contents buf
      in
      let outputs = List.filter (fun (_, role) -> role = "outputs") operands in
      let inputs = List.filter (fun (_, role) -> role <> "outputs") operands in
      let constraints =
        String.concat ","
          (List.map (fun _ -> "=r") outputs
          @ List.map (fun _ -> "r") inputs
          @ List.mapi (fun i _ -> string_of_int i) outputs
          @ List.map (fun c -> "~{" ^ c ^ "}") clobbers)
      in
      let arg_text =
        String.concat ", "
          (List.map
             (fun ((v : Mir.value), _) ->
               Printf.sprintf "%s %s" (T.llvm_ty ctx v.Mir.vty) (S.operand st v))
             (inputs @ outputs))
      in
      (* LLVM IR string escaping: %S would emit \n, which the IR
         parser does not turn back into a newline in asm templates. *)
      let template =
        let buf = Buffer.create (String.length template + 16) in
        String.iter
          (fun c ->
            match c with
            | '\n' -> Buffer.add_string buf "\\0A"
            | '\t' -> Buffer.add_string buf "\\09"
            | '"' -> Buffer.add_string buf "\\22"
            | '\\' -> Buffer.add_string buf "\\5C"
            | c -> Buffer.add_char buf c)
          template;
        Buffer.contents buf
      in
      let dialect =
        match ctx.target.arch with
        | Va_base.Target.X86_64 | Va_base.Target.X86 -> " inteldialect"
        | _ -> ""
      in
      let result_ty =
        match outputs with
        | [] -> "void"
        | [ (v, _) ] -> T.llvm_ty ctx v.Mir.vty
        | many ->
            "{ "
            ^ String.concat ", "
                (List.map
                   (fun ((v : Mir.value), _) -> T.llvm_ty ctx v.Mir.vty)
                   many)
            ^ " }"
      in
      match result with
      | Some r when outputs <> [] ->
          assign_typed st result
            (Printf.sprintf "call %s asm sideeffect%s \"%s\", %S(%s)" result_ty
               dialect template constraints arg_text);
          ignore r
      | Some r ->
          S.line st
            (Printf.sprintf "  call void asm sideeffect%s \"%s\", %S(%s)"
               dialect template constraints arg_text);
          assign st result (T.zero ctx r.Mir.vty)
      | None ->
          if outputs = [] then
            S.line st
              (Printf.sprintf "  call void asm sideeffect%s \"%s\", %S(%s)"
                 dialect template constraints arg_text)
          else
            S.line st
              (Printf.sprintf
                 "  %%asm.discard = call %s asm sideeffect%s \"%s\", %S(%s)"
                 result_ty dialect template constraints arg_text))
  | Mir.Global_ref path ->
      assign st result ("@va.global." ^ T.sanitize (String.concat "." path))
  | (Mir.Fn_ref path | Mir.Fn_value path) as desc -> (
      match result with
      | Some r ->
          let joined = String.concat "." path in
          st.S.origins <- (r.Mir.vid, joined) :: st.S.origins;
          let agg = S.fresh st in
          if S.is_magic_fn path r then
            (* Intercepted built-in: the value itself is never called
               indirectly; a null function pointer keeps the IR valid. *)
            S.line st
              (Printf.sprintf
                 "  %s = insertvalue { ptr, ptr } zeroinitializer, ptr null, 0"
                 agg)
          else
            let symbol =
              match desc with
              | Mir.Fn_value _ -> S.fn_thunk_symbol st.S.env path r
              | Mir.Fn_ref _ -> S.fn_target_symbol st.S.env path
              | _ -> S.fn_target_symbol st.S.env path
            in
            (match desc with
            | Mir.Fn_ref _ -> st.S.direct <- (r.Mir.vid, symbol) :: st.S.direct
            | Mir.Fn_value _ -> ()
            | _ -> ());
            S.line st
              (Printf.sprintf
                 "  %s = insertvalue { ptr, ptr } zeroinitializer, ptr @%s, 0"
                 agg symbol);
            assign st result agg
      | None -> ())
  | Mir.Discriminant (v, path) ->
      let tag = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" tag
           (T.llvm_ty ctx v.Mir.vty) (S.operand st v));
      assign_typed st result
        (Printf.sprintf "icmp eq i32 %s, %d" tag
           (T.variant_index ctx v.Mir.vty path))
  | Mir.Defer_mark _ -> ()
