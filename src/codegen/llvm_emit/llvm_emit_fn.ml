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
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_tuple _
  | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _
  | Hir.Ty_error_union _ | Hir.Ty_error | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      op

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
      assign_typed st result
        (Printf.sprintf "load %s, ptr %s"
           (T.llvm_ty ctx slot.Mir.sty)
           (slot_name slot))
  | Mir.Store (slot, v) ->
      let op = V.convert st v (S.operand st v) slot.Mir.sty in
      S.line st
        (Printf.sprintf "  store %s %s, ptr %s"
           (T.llvm_ty ctx slot.Mir.sty)
           op (slot_name slot))
  | Mir.Load_ptr p -> (
      match result with
      | Some r when not (T.is_void r.Mir.vty) ->
          assign_typed st result
            (Printf.sprintf "load %s, ptr %s" (T.llvm_ty ctx r.Mir.vty)
               (S.operand st p))
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())
  | Mir.Store_ptr (p, v) ->
      S.line st
        (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx v.Mir.vty)
           (S.operand st v) (S.operand st p))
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
        (Printf.sprintf "getelementptr %s, ptr %s, i64 %s" (T.llvm_ty ctx elem)
           ptr idx)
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
            let bits_n = Option.value (T.int_bits ctx a.Mir.vty) ~default:64 in
            let min_v =
              if bits_n >= 64 then "-9223372036854775808"
              else string_of_int (-(1 lsl (bits_n - 1)))
            in
            let bad = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = icmp eq %s %s, %s" bad ll aop min_v);
            S.branch_on st bad unwind "integer overflow";
            assign_typed st result (Printf.sprintf "sub %s 0, %s" ll aop))
          else assign_typed st result (Printf.sprintf "sub %s 0, %s" ll aop)
      | Ast.Not | Ast.Bit_not ->
          assign_typed st result (Printf.sprintf "xor %s %s, -1" ll aop)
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
      assign st result (V.convert st v (S.operand st v) target)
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
      | Hir.Ty_optional _ ->
          let present = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = extractvalue %s %s, 0" present
               (T.llvm_ty ctx v.Mir.vty) (S.operand st v));
          assign_typed st result (Printf.sprintf "xor i1 %s, true" present)
      | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
      | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_pointer _
      | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
      | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
      | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
      | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
      | Hir.Ty_type | Hir.Ty_invalid ->
          assign_typed st result
            (Printf.sprintf "icmp eq ptr %s, null" (S.operand st v)))
  | Mir.Make_slice (base, start, len) -> (
      match result with
      | Some r ->
          let elem = elem_ty r.Mir.vty in
          let ptr = base_ptr st base in
          let start_op =
            V.convert st start (S.operand st start) (Hir.Ty_int Hir.Isize)
          in
          let start_ptr = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 %s" start_ptr
               (T.llvm_ty ctx elem) ptr start_op);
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
               (T.fn_symbol name));
          assign_typed st result
            (Printf.sprintf "insertvalue { ptr, ptr } %s, ptr %s, 1" agg env);
          ignore r
      | None -> ())
  | Mir.Asm (template, operands, clobbers) -> (
      (* {0} placeholders become LLVM $0; outputs first (=r), then
         inputs (r), then ~{clobber} (D-SYS-2). *)
      let template =
        let buf = Buffer.create (String.length template) in
        let i = ref 0 in
        while !i < String.length template do
          if
            template.[!i] = '{'
            && !i + 2 < String.length template
            && template.[!i + 2] = '}'
            && template.[!i + 1] >= '0'
            && template.[!i + 1] <= '9'
          then (
            Buffer.add_char buf '$';
            Buffer.add_char buf template.[!i + 1];
            i := !i + 3)
          else (
            Buffer.add_char buf template.[!i];
            incr i)
        done;
        Buffer.contents buf
      in
      let outputs = List.filter (fun (_, role) -> role = "outputs") operands in
      let inputs = List.filter (fun (_, role) -> role <> "outputs") operands in
      let ordered = outputs @ inputs in
      let constraints =
        String.concat ","
          (List.map
             (fun (_, role) -> if role = "outputs" then "=r" else "r")
             ordered
          @ List.mapi (fun i _ -> string_of_int i) outputs
          @ List.map (fun c -> "~{" ^ c ^ "}") clobbers)
      in
      let arg_text =
        String.concat ", "
          (List.map
             (fun ((v : Mir.value), _) ->
               Printf.sprintf "%s %s" (T.llvm_ty ctx v.Mir.vty) (S.operand st v))
             ordered)
      in
      match result with
      | Some r when not (T.is_void r.Mir.vty) ->
          assign_typed st result
            (Printf.sprintf "call %s asm sideeffect %S, %S(%s)"
               (T.llvm_ty ctx r.Mir.vty) template constraints arg_text)
      | Some r ->
          S.line st
            (Printf.sprintf "  call void asm sideeffect %S, %S(%s)" template
               constraints arg_text);
          assign st result (T.zero ctx r.Mir.vty)
      | None ->
          S.line st
            (Printf.sprintf "  call void asm sideeffect %S, %S(%s)" template
               constraints arg_text))
  | Mir.Global_ref path ->
      assign st result ("@va.global." ^ T.sanitize (String.concat "." path))
  | Mir.Fn_ref path -> (
      match result with
      | Some r ->
          let joined = String.concat "." path in
          st.S.origins <- (r.Mir.vid, joined) :: st.S.origins;
          let symbol =
            match path with
            | [ name ]
              when match List.assoc_opt name st.S.env.local_fns with
                   | Some fn -> fn.Mir.fextern <> None
                   | None -> false ->
                name
            | [ name ] when List.mem_assoc name st.S.env.local_fns ->
                T.fn_symbol name
            | [ name ] -> "va.method." ^ T.sanitize name
            | _ -> (
                match List.assoc_opt joined st.S.env.local_fns with
                | Some _ -> T.fn_symbol joined
                | None ->
                    (* User-module path (import literal contains . or /):
                       symbol matches driver-renamed imported fn. *)
                    if
                      List.exists
                        (fun seg ->
                          String.contains seg '.' || String.contains seg '/')
                        path
                    then T.fn_symbol joined
                    else "va.ext." ^ T.sanitize joined)
          in
          let agg = S.fresh st in
          S.line st
            (Printf.sprintf
               "  %s = insertvalue { ptr, ptr } zeroinitializer, ptr @%s, 0" agg
               symbol);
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

let emit_terminator st (term : Mir.terminator) =
  st.S.cur_span <- term.Mir.tspan;
  let ctx = st.S.env.ctx in
  match term.Mir.tdesc with
  | Mir.Jump (bid, _args) -> S.line st (Printf.sprintf "  br label %%bb%d" bid)
  | Mir.Branch (cond, then_bid, _, else_bid, _) ->
      let cond_op =
        if T.llvm_ty ctx cond.Mir.vty = "i1" then S.operand st cond
        else
          let r = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = icmp ne %s %s, 0" r
               (T.llvm_ty ctx cond.Mir.vty)
               (S.operand st cond));
          r
      in
      S.line st
        (Printf.sprintf "  br i1 %s, label %%bb%d, label %%bb%d" cond_op
           then_bid else_bid)
  | Mir.Switch (scrutinee, cases, default) ->
      let tag =
        match scrutinee.Mir.vty with
        | Hir.Ty_named _ ->
            let r = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = extractvalue %s %s, 0" r
                 (T.llvm_ty ctx scrutinee.Mir.vty)
                 (S.operand st scrutinee));
            ("i32", r)
        | Hir.Ty_bool -> ("i1", S.operand st scrutinee)
        | Hir.Ty_void | Hir.Ty_never | Hir.Ty_int _ | Hir.Ty_float _
        | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
        | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
        | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
        | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
        | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
        | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
            (T.llvm_ty ctx scrutinee.Mir.vty, S.operand st scrutinee)
      in
      let ll, op = tag in
      S.line st (Printf.sprintf "  switch %s %s, label %%bb%d [" ll op default);
      List.iter
        (fun (key, bid) ->
          let value =
            match int_of_string_opt key with
            | Some n -> string_of_int n
            | None ->
                if key = "true" then "1"
                else if key = "false" then "0"
                else
                  string_of_int (T.variant_index ctx scrutinee.Mir.vty [ key ])
          in
          S.line st (Printf.sprintf "    %s %s, label %%bb%d" ll value bid))
        cases;
      S.line st "  ]"
  | Mir.Return value -> (
      S.line st "  call void @__va_frame_pop()";
      match (st.S.fn.Mir.fret, value) with
      | (Hir.Ty_void | Hir.Ty_never), _ -> S.line st "  ret void"
      | ret, Some v ->
          let op = V.convert st v (S.operand st v) ret in
          S.line st (Printf.sprintf "  ret %s %s" (T.llvm_ty ctx ret) op)
      | ret, None ->
          S.line st
            (Printf.sprintf "  ret %s %s" (T.llvm_ty ctx ret) (T.zero ctx ret)))
  | Mir.Trap kind ->
      S.panic_set st (Llvm_emit_runtime.kind_message kind);
      S.propagate st
  | Mir.Resume_panic -> S.propagate st

let predecessors (fn : Mir.fn) =
  List.fold_left
    (fun acc (block : Mir.block) ->
      let edges =
        match block.Mir.bterm.Mir.tdesc with
        | Mir.Jump (bid, args) -> [ (bid, args) ]
        | Mir.Branch (_, t, targs, e, eargs) -> [ (t, targs); (e, eargs) ]
        | Mir.Switch (_, cases, default) ->
            (default, []) :: List.map (fun (_, bid) -> (bid, [])) cases
        | Mir.Return _ | Mir.Trap _ | Mir.Resume_panic -> []
      in
      (* Panic edges from instructions. *)
      let panic_edges =
        List.filter_map
          (fun (instr : Mir.instr) ->
            Option.map (fun bid -> (bid, [])) instr.Mir.iunwind)
          block.Mir.binstrs
      in
      List.fold_left
        (fun acc (bid, args) ->
          let existing = Option.value (List.assoc_opt bid acc) ~default:[] in
          (bid, (block.Mir.bid, args) :: existing) :: List.remove_assoc bid acc)
        acc (edges @ panic_edges))
    [] fn.Mir.fblocks

let emit_fn env (fn : Mir.fn) =
  let st = S.create env fn in
  let ctx = env.S.ctx in
  let symbol =
    match fn.Mir.fextern with
    | Some _ when fn.Mir.fhas_body -> "va.impl." ^ T.sanitize fn.Mir.fname
    | Some _ | None -> T.fn_symbol fn.Mir.fname
  in
  let params =
    String.concat ", "
      (List.map
         (fun (p : Mir.value) ->
           Printf.sprintf "%s %%v%d" (T.llvm_ty ctx p.Mir.vty) p.Mir.vid)
         fn.Mir.fparams)
  in
  let attrs =
    match ctx.T.target.Va_base.Target.arch with
    | Va_base.Target.Wasm32 -> ""
    | Va_base.Target.X86_64 | Va_base.Target.Aarch64 | Va_base.Target.Riscv64
    | Va_base.Target.X86 | Va_base.Target.Arm ->
        " \"probe-stack\"=\"inline-asm\""
  in
  (* Pass 1: emit each block body, recording its exit label (synthetic
     continuation blocks change the real predecessor name for phis). *)
  let bodies =
    List.mapi
      (fun block_index (block : Mir.block) ->
        st.S.cur_label <- "bb" ^ string_of_int block.Mir.bid;
        let start = Buffer.length st.S.buf in
        if block_index = 0 then (
          S.line st
            (Printf.sprintf "  call void @__va_frame_push(%s)"
               (S.fn_name_args st));
          List.iter
            (fun (slot : Mir.slot) ->
              S.line st
                (Printf.sprintf "  %s = alloca %s" (slot_name slot)
                   (T.llvm_ty ctx slot.Mir.sty));
              S.line st
                (Printf.sprintf "  store %s %s, ptr %s"
                   (T.llvm_ty ctx slot.Mir.sty)
                   (T.zero ctx slot.Mir.sty) (slot_name slot)))
            fn.Mir.fslots);
        List.iter (emit_instr st) block.Mir.binstrs;
        emit_terminator st block.Mir.bterm;
        let text =
          String.sub (Buffer.contents st.S.buf) start
            (Buffer.length st.S.buf - start)
        in
        (block, text, st.S.cur_label))
      fn.Mir.fblocks
  in
  let exit_label bid =
    match List.find_opt (fun (b, _, _) -> b.Mir.bid = bid) bodies with
    | Some (_, _, label) -> label
    | None -> "bb" ^ string_of_int bid
  in
  let preds = predecessors fn in
  let out = Buffer.create 8192 in
  Buffer.add_string out
    (Printf.sprintf "define %s @%s(%s)%s {\n"
       (T.llvm_ty ctx fn.Mir.fret)
       symbol params attrs);
  List.iteri
    (fun block_index ((block : Mir.block), body, _) ->
      Buffer.add_string out (Printf.sprintf "bb%d:\n" block.Mir.bid);
      if block_index > 0 then
        List.iteri
          (fun param_index (param : Mir.value) ->
            if T.is_void param.Mir.vty then
              st.S.aliases <-
                (param.Mir.vid, T.zero ctx param.Mir.vty) :: st.S.aliases
            else
              let incoming =
                Option.value (List.assoc_opt block.Mir.bid preds) ~default:[]
              in
              (* Deduplicate predecessor blocks (panic + normal edges from
               the same MIR block share one phi entry per LLVM block;
               synthetic panic labels are distinct). *)
              let entries =
                List.concat_map
                  (fun (pred_bid, args) ->
                    let op =
                      match List.nth_opt args param_index with
                      | Some arg -> S.operand st arg
                      | None -> T.zero ctx param.Mir.vty
                    in
                    let normal =
                      if
                        args = []
                        && List.mem_assoc block.Mir.bid st.S.panic_edges
                        && not
                             (match
                                List.find_opt
                                  (fun (b, _, _) -> b.Mir.bid = pred_bid)
                                  bodies
                              with
                             | Some (b, _, _) ->
                                 List.mem block.Mir.bid
                                   (Mir.successors b.Mir.bterm.Mir.tdesc)
                             | None -> false)
                      then []
                      else
                        [
                          Printf.sprintf "[ %s, %%%s ]" op (exit_label pred_bid);
                        ]
                    in
                    normal)
                  incoming
              in
              let panic_entries =
                List.filter_map
                  (fun (bid, label) ->
                    if bid = block.Mir.bid then
                      Some
                        (Printf.sprintf "[ %s, %%%s ]"
                           (T.zero ctx param.Mir.vty) label)
                    else None)
                  st.S.panic_edges
              in
              match entries @ panic_entries with
              | [] ->
                  st.S.aliases <-
                    (param.Mir.vid, T.zero ctx param.Mir.vty) :: st.S.aliases
              | all ->
                  Buffer.add_string out
                    (Printf.sprintf "  %%v%d = phi %s %s\n" param.Mir.vid
                       (T.llvm_ty ctx param.Mir.vty)
                       (String.concat ", " all)))
          block.Mir.bparams;
      Buffer.add_string out body)
    bodies;
  Buffer.add_string out "}\n";
  Buffer.contents out
