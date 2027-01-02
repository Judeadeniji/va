(* Clone and pre-scan emission for checked-loop versioning;
   see mir_checked_loop.ml for the proof obligations. *)

open Va_hir
open Mir_checked_common
module Ast = Va_syntax.Ast

let clone_loop ctx lp unwrap =
  let remap = ref [] in
  let value (v : Mir.value) =
    match List.assoc_opt v.Mir.vid !remap with Some v' -> v' | None -> v
  in
  let values vs = List.map value vs in
  let desc = function
    | ( Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Load _
      | Mir.Addr_of _ | Mir.Global_ref _ | Mir.Fn_ref _ | Mir.Fn_value _ ) as d
      ->
        d
    | Mir.Store (slot, v) -> Mir.Store (slot, value v)
    | Mir.Load_ptr v -> Mir.Load_ptr (value v)
    | Mir.Store_ptr (a, v) -> Mir.Store_ptr (value a, value v)
    | Mir.Field_addr (v, f) -> Mir.Field_addr (value v, f)
    | Mir.Index_addr (a, i) -> Mir.Index_addr (value a, value i)
    | Mir.Binary (op, a, b, checked) ->
        Mir.Binary (op, value a, value b, checked)
    | Mir.Unary (op, v) -> Mir.Unary (op, value v)
    | Mir.Call (f, args, kind) -> Mir.Call (value f, values args, kind)
    | Mir.Intrinsic (name, ty, s, args) ->
        Mir.Intrinsic (name, ty, s, values args)
    | Mir.Convert (v, ty) -> Mir.Convert (value v, ty)
    | Mir.Aggregate (kind, vs) -> Mir.Aggregate (kind, values vs)
    | Mir.Extract (v, f) -> Mir.Extract (value v, f)
    | Mir.Make_optional v -> Mir.Make_optional (Option.map value v)
    | Mir.Make_error_union (v, e) -> Mir.Make_error_union (value v, e)
    | Mir.Is_error v -> Mir.Is_error (value v)
    | Mir.Unwrap_error v -> Mir.Unwrap_error (value v)
    | Mir.Unwrap_optional v -> Mir.Unwrap_optional (value v)
    | Mir.Is_null v -> Mir.Is_null (value v)
    | Mir.Make_slice (a, b, c) -> Mir.Make_slice (value a, value b, value c)
    | Mir.Slice_len v -> Mir.Slice_len (value v)
    | Mir.Bounds_check (a, b) -> Mir.Bounds_check (value a, value b)
    | Mir.Utf8_boundary_check (a, b, c) ->
        Mir.Utf8_boundary_check (value a, value b, value c)
    | Mir.Make_range (a, b, i) -> Mir.Make_range (value a, value b, i)
    | Mir.Closure (name, vs) -> Mir.Closure (name, values vs)
    | Mir.Asm (text, args, clobbers) ->
        Mir.Asm (text, List.map (fun (v, s) -> (value v, s)) args, clobbers)
    | Mir.Discriminant (v, path) -> Mir.Discriminant (value v, path)
    | Mir.Defer_mark _ as d -> d
  in
  let header_bid = fresh_bid ctx in
  let body_bid = fresh_bid ctx in
  let step_bid = fresh_bid ctx in
  let target bid =
    if bid = lp.header.Mir.bid then header_bid
    else if bid = lp.body.Mir.bid then body_bid
    else if bid = lp.step.Mir.bid then step_bid
    else bid
  in
  let clone_block (b : Mir.block) bid name =
    let instrs =
      List.map
        (fun (i : Mir.instr) ->
          let result =
            Option.map
              (fun (r : Mir.value) ->
                let r' = fresh_value ctx r.Mir.vty r.Mir.vname in
                remap := (r.Mir.vid, r') :: !remap;
                r')
              i.Mir.iresult
          in
          let d = desc i.Mir.idesc in
          let d =
            match (d, i.Mir.iresult) with
            | Mir.Binary (Ast.Add, a, c, true), Some r
              when List.mem r.Mir.vid unwrap || b.Mir.bid = lp.step.Mir.bid ->
                Mir.Binary (Ast.Add_wrap, a, c, false)
            | Mir.Binary (Ast.Sub, a, c, true), Some r
              when List.mem r.Mir.vid unwrap ->
                Mir.Binary (Ast.Sub_wrap, a, c, false)
            | Mir.Binary (Ast.Mul, a, c, true), Some r
              when List.mem r.Mir.vid unwrap ->
                Mir.Binary (Ast.Mul_wrap, a, c, false)
            | _ -> d
          in
          { i with Mir.iresult = result; idesc = d })
        b.Mir.binstrs
    in
    let term =
      match b.Mir.bterm.Mir.tdesc with
      | Mir.Jump (bid, args) -> Mir.Jump (target bid, values args)
      | Mir.Branch (cond, t, targs, f, fargs, pruned) ->
          Mir.Branch
            (value cond, target t, values targs, target f, values fargs, pruned)
      | Mir.Switch (v, cases, default) ->
          Mir.Switch
            ( value v,
              List.map (fun (k, bid) -> (k, target bid)) cases,
              target default )
      | Mir.Return v -> Mir.Return (Option.map value v)
      | Mir.Trap _ | Mir.Resume_panic -> b.Mir.bterm.Mir.tdesc
    in
    {
      Mir.bid;
      bname = name;
      bparams = [];
      binstrs = instrs;
      bterm = { b.Mir.bterm with Mir.tdesc = term };
    }
  in
  let header = clone_block lp.header header_bid "for.header.fast" in
  let body = clone_block lp.body body_bid "for.body.fast" in
  let step = clone_block lp.step step_bid "for.step.fast" in
  (header_bid, [ header; body; step ])

(* A pre-scan loop over [src] checking [lo <= src[i] <= hi],
   accumulating into [flag_slot]. Enters with the index slot at
   0 and the flag true; leaves through [decide_bid] with the
   index reset to 0. *)
let scan_blocks ctx lp flag_slot lo hi decide_bid =
  let header_bid = fresh_bid ctx in
  let body_bid = fresh_bid ctx in
  let step_bid = fresh_bid ctx in
  let hb = { ctx; instrs = [] } in
  let index = load_slot hb lp.index_slot in
  let src = load_slot hb lp.src_slot in
  let len = slice_len hb src in
  let cond = bin hb Ast.Lt bool_ty index len in
  let header =
    block header_bid "checked.scan.header" hb.instrs
      (Mir.Branch (cond, body_bid, [], decide_bid, [], false))
  in
  let bb = { ctx; instrs = [] } in
  let src = load_slot bb lp.src_slot in
  let index = load_slot bb lp.index_slot in
  let len = slice_len bb src in
  emit_unit bb (Mir.Bounds_check (index, len));
  let addr =
    emit bb (Hir.Ty_pointer i64_ty) "checked.addr" (Mir.Index_addr (src, index))
  in
  let elem = emit bb i64_ty "checked.elem" (Mir.Load_ptr addr) in
  let lo_v = const_i64 bb lo in
  let hi_v = const_i64 bb hi in
  let ge_lo = bin bb Ast.Ge bool_ty elem lo_v in
  let le_hi = bin bb Ast.Le bool_ty elem hi_v in
  let in_range = bin bb Ast.And bool_ty ge_lo le_hi in
  let flag = load_slot bb flag_slot in
  let flag' = bin bb Ast.And bool_ty flag in_range in
  emit_unit bb (Mir.Store (flag_slot, flag'));
  let body =
    block body_bid "checked.scan.body" bb.instrs (Mir.Jump (step_bid, []))
  in
  let sb = { ctx; instrs = [] } in
  let index = load_slot sb lp.index_slot in
  let one = const_usize sb 1 in
  let next = bin sb Ast.Add_wrap usize_ty index one in
  emit_unit sb (Mir.Store (lp.index_slot, next));
  let step =
    block step_bid "checked.scan.step" sb.instrs (Mir.Jump (header_bid, []))
  in
  (header_bid, [ header; body; step ])
