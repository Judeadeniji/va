open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value
module C = Llvm_emit_call
module Ops = Llvm_emit_ops
module Abi = Llvm_emit_abi
module Ast = Va_syntax.Ast

let slot_name = Llvm_emit_instr.slot_name
let result_name = Llvm_emit_instr.result_name
let assign = Ops.assign
let assign_typed = Ops.assign_typed
let emit_instr = Llvm_emit_instr.emit_instr

(* Frame push and pop must agree exactly, or the recorded depth drifts. *)
let pushes_frame env (fn : Mir.fn) =
  List.mem fn.Mir.fname env.S.frame_push
  || env.S.sanitize_access || env.S.sanitize_thread

let emit_terminator st (term : Mir.terminator) =
  st.S.cur_span <- term.Mir.tspan;
  let ctx = st.S.env.ctx in
  match term.Mir.tdesc with
  | Mir.Jump (bid, _args) -> S.line st (Printf.sprintf "  br label %%bb%d" bid)
  | Mir.Branch (cond, then_bid, _, else_bid, _, _) ->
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
        | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _
        | Hir.Ty_record _ | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _
        | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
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
      if pushes_frame st.S.env st.S.fn then
        S.line st "  call void @__va_frame_pop()";
      match (st.S.fn.Mir.fret, value) with
      | ret, Some v when Abi.is_large_internal ctx ret ->
          let op = V.convert st v (S.operand st v) ret in
          S.line st
            (Printf.sprintf "  store %s %s, ptr %%sret" (T.llvm_ty ctx ret) op);
          S.line st "  ret void"
      | ret, None when Abi.is_large_internal ctx ret ->
          S.line st
            (Printf.sprintf "  store %s %s, ptr %%sret" (T.llvm_ty ctx ret)
               (T.zero ctx ret));
          S.line st "  ret void"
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
        | Mir.Branch (_, t, targs, e, eargs, _) -> [ (t, targs); (e, eargs) ]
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
  let dbg_subprogram =
    if env.S.debug then (
      let line_no, _ = S.line_col_of env fn.Mir.fspan in
      let id =
        S.dbg_meta env
          (Printf.sprintf
             "distinct !DISubprogram(name: \"%s\", scope: !3, file: !3, line: \
              %d, type: !5, scopeLine: %d, unit: !0, retainedNodes: !6)"
             fn.Mir.fname line_no line_no)
      in
      st.S.dbg_scope <- Some id;
      st.S.cur_span <- fn.Mir.fspan;
      Some id)
    else None
  in
  let ctx = env.S.ctx in
  let symbol =
    match fn.Mir.fextern with
    | Some _ when fn.Mir.fhas_body -> "va.impl." ^ T.sanitize fn.Mir.fname
    | Some _ | None -> T.fn_symbol_ctx ctx fn.Mir.fname
  in
  let params =
    let sret =
      if Abi.is_large_internal ctx fn.Mir.fret then
        [
          Printf.sprintf "ptr noalias sret(%s) %%sret"
            (T.llvm_ty ctx fn.Mir.fret);
        ]
      else []
    in
    String.concat ", "
      (sret
      @ List.concat_map
          (fun (p : Mir.value) ->
            if Abi.is_large_internal ctx p.Mir.vty then
              [ Printf.sprintf "ptr noalias readonly %%v%d.ptr" p.Mir.vid ]
            else if Abi.is_two_word p.Mir.vty then
              [
                Printf.sprintf "ptr %%v%d.ptr" p.Mir.vid;
                Printf.sprintf "i%d %%v%d.len" (T.ptr_bits ctx) p.Mir.vid;
              ]
            else
              [ Printf.sprintf "%s %%v%d" (T.llvm_ty ctx p.Mir.vty) p.Mir.vid ])
          fn.Mir.fparams)
  in
  let hint_attrs =
    (match fn.Mir.finline with
      | Some "always" -> " alwaysinline"
      | Some "never" -> " noinline"
      | Some _ -> " inlinehint"
      | None -> "")
    ^ if fn.Mir.fcold then " cold" else ""
  in
  let attrs =
    hint_attrs
    ^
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
        st.S.cur_bid <- block.Mir.bid;
        let start = Buffer.length st.S.buf in
        if block_index = 0 then (
          List.iter
            (fun (p : Mir.value) ->
              if Abi.is_large_internal ctx p.Mir.vty then
                S.line st
                  (Printf.sprintf "  %%v%d = load %s, ptr %%v%d.ptr" p.Mir.vid
                     (T.llvm_ty ctx p.Mir.vty) p.Mir.vid)
              else if Abi.is_two_word p.Mir.vty then (
                let ll = T.llvm_ty ctx p.Mir.vty in
                let bits = T.ptr_bits ctx in
                S.line st
                  (Printf.sprintf
                     "  %%v%d.piece = insertvalue %s zeroinitializer, \
                      ptr                       %%v%d.ptr, 0"
                     p.Mir.vid ll p.Mir.vid);
                S.line st
                  (Printf.sprintf
                     "  %%v%d = insertvalue %s %%v%d.piece, i%d %%v%d.len, 1"
                     p.Mir.vid ll p.Mir.vid bits p.Mir.vid)))
            fn.Mir.fparams;
          (* Only recorded frames pay the push/pop; see
             [Llvm_emit_state.frame_push_fns]. Sanitizer checks can
             panic from anywhere, so they keep every frame. *)
          if pushes_frame env fn then
            S.line st
              (Printf.sprintf "  call void @__va_frame_push(%s)"
                 (S.fn_name_args st));
          List.iter
            (fun (slot : Mir.slot) ->
              S.line st
                (Printf.sprintf "  %s = alloca %s" (slot_name slot)
                   (T.llvm_ty ctx slot.Mir.sty));
              S.emit_store st slot.Mir.sty (T.zero ctx slot.Mir.sty)
                (slot_name slot);
              match dbg_subprogram with
              | Some scope ->
                  let line_no, _ = S.line_col_of env slot.Mir.sspan in
                  let var_id =
                    S.dbg_meta env
                      (Printf.sprintf
                         "!DILocalVariable(name: \"%s\", scope: !%d, file: !3, \
                          line: %d, type: !4)"
                         slot.Mir.sname scope line_no)
                  in
                  let expr_id = S.dbg_meta env "!DIExpression()" in
                  S.line st
                    (Printf.sprintf
                       "  call void @llvm.dbg.declare(metadata ptr %s, \
                        metadata !%d, metadata !%d)"
                       (slot_name slot) var_id expr_id)
              | None -> ())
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
    (Printf.sprintf "define %s @%s(%s)%s%s {\n"
       (Abi.internal_ret_ty ctx fn.Mir.fret)
       symbol params attrs
       (match dbg_subprogram with
       | Some id -> Printf.sprintf " !dbg !%d" id
       | None -> ""));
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
      if block_index = 0 then
        List.iter
          (fun text -> Buffer.add_string out (text ^ "\n"))
          (List.rev st.S.entry_allocas);
      Buffer.add_string out body)
    bodies;
  Buffer.add_string out "}\n";
  Buffer.contents out
