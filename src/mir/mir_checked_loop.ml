(* Checked-loop versioning.

   Checked arithmetic lowers to an overflow intrinsic plus a panic
   branch per element, which LLVM cannot vectorize. For two loop
   shapes this pass proves at runtime, once, that no element can
   overflow, and runs a clone of the loop with wrapping arithmetic
   (which vectorizes) only when the proof holds. Otherwise the
   original checked loop runs unchanged. No fast-math, no nsw:
   the fast clone is ordinary wrapping arithmetic whose results
   the proof shows equal the checked results.

   Shape 1, slice sum: [total += xs[i]] (or [total += i64(xs[i])])
   over [for i in 0..xs.len], [total: i64]. Every prefix sum is
   bounded by [len * B] where [B] bounds each element. The check
   requires [len * B <= 2^62] and [total] inside
   [[min_int + len*B, max_int - len*B]], so every intermediate
   [total + prefix] stays in [i64] range: the checked loop cannot
   panic, and wrapping adds compute the same value. [B] comes
   from the element type for elements of at most 32 bits
   ([B = 2^32], [len <= 2^30]); for [i64] elements a pre-scan
   establishes [|xs[i]| <= 2^40] for all [i] ([len <= 2^22]).
   The scan only reads, and the accumulator slot's address is
   never taken in the function, so the slice cannot alias the
   accumulator and change elements mid-loop.

   Shape 2, slice map: [dst[i] = a * src[i] + b] shapes (one
   checked multiply and/or add/subtract by constants) over
   [[]i64]. The affine form has a safe input interval: inputs in
   it make every checked step fit. A pre-scan checks every
   [src[i]] is in the interval, and a pointer check requires
   [dst] and [src] to be the same slice start or disjoint, so
   the values scanned are the values the fast loop reads (a
   shifted overlap could feed written values back as inputs).
   Bounds checks stay in the fast clone, so a short [dst] panics
   at the same index after the same stores. When the scan or the
   alias check fails, the original loop runs and panics at
   exactly the element it would have without this pass.

   Anything else keeps the checked loop: other shapes, defer or
   unwind edges in the loop, calls in the body, and loops whose
   entry shape is not the plain for-range lowering. *)

open Va_hir
module Ast = Va_syntax.Ast
open Mir_checked_common
open Mir_checked_emit

let find_block fn bid =
  List.find_opt (fun (b : Mir.block) -> b.Mir.bid = bid) fn.Mir.fblocks

let incoming fn bid =
  List.filter
    (fun (b : Mir.block) -> List.mem bid (Mir.successors b.Mir.bterm.Mir.tdesc))
    fn.Mir.fblocks

let recognize_loop defs fn (header : Mir.block) =
  if header.Mir.bname <> "for.header" || header.Mir.bparams <> [] then None
  else
    match header.Mir.bterm.Mir.tdesc with
    | Mir.Branch (cond, body_bid, [], exit_bid, [], _) -> (
        match (find_block fn body_bid, find_block fn exit_bid) with
        | Some body, Some _exit
          when body.Mir.bname = "for.body" && body.Mir.bparams = [] -> (
            match body.Mir.bterm.Mir.tdesc with
            | Mir.Jump (step_bid, []) -> (
                match find_block fn step_bid with
                | Some step
                  when step.Mir.bname = "for.step"
                       && step.Mir.bparams = []
                       && step.Mir.bterm.Mir.tdesc
                          = Mir.Jump (header.Mir.bid, []) -> (
                    let preds =
                      List.filter
                        (fun (b : Mir.block) ->
                          b.Mir.bid <> step_bid
                          && List.mem header.Mir.bid
                               (Mir.successors b.Mir.bterm.Mir.tdesc))
                        fn.Mir.fblocks
                    in
                    match preds with
                    | [ pred ]
                      when pred.Mir.bterm.Mir.tdesc
                           = Mir.Jump (header.Mir.bid, [])
                           && List.length (incoming fn body_bid) = 1
                           && List.length (incoming fn step_bid) = 1
                           && List.length (incoming fn exit_bid) = 1 -> (
                        (* cond: index < src.len *)
                        match def_of defs cond with
                        | Some
                            {
                              Mir.idesc =
                                Mir.Binary (Ast.Lt, index_v, len_v, false);
                              _;
                            } -> (
                            match
                              (load_slot_of defs index_v, def_of defs len_v)
                            with
                            | Some index_slot, Some len_instr -> (
                                match len_instr.Mir.idesc with
                                | Mir.Slice_len slice_v -> (
                                    match load_slot_of defs slice_v with
                                    | Some src_slot ->
                                        (* body binds i from the header
                                           index value *)
                                        let i_slot =
                                          List.find_map
                                            (fun (i : Mir.instr) ->
                                              match i.Mir.idesc with
                                              | Mir.Store (slot, v)
                                                when v.Mir.vid = index_v.Mir.vid
                                                ->
                                                  Some slot
                                              | _ -> None)
                                            body.Mir.binstrs
                                        in
                                        let pred_zeroes_index =
                                          List.exists
                                            (fun (i : Mir.instr) ->
                                              match i.Mir.idesc with
                                              | Mir.Store (slot, v)
                                                when slot.Mir.sid
                                                     = index_slot.Mir.sid ->
                                                  const_of defs v = Some 0L
                                              | _ -> false)
                                            pred.Mir.binstrs
                                        in
                                        let no_unwind =
                                          List.for_all
                                            (fun (b : Mir.block) ->
                                              List.for_all
                                                (fun (i : Mir.instr) ->
                                                  i.Mir.iunwind = None)
                                                b.Mir.binstrs)
                                            [ header; body; step ]
                                        in
                                        if
                                          pred_zeroes_index && no_unwind
                                          && i_slot <> None
                                        then
                                          Some
                                            {
                                              header;
                                              body;
                                              step;
                                              exit_bid;
                                              pred_bid = pred.Mir.bid;
                                              index_slot;
                                              src_slot;
                                              i_slot = Option.get i_slot;
                                            }
                                        else None
                                    | None -> None)
                                | _ -> None)
                            | _ -> None)
                        | _ -> None)
                    | _ -> None)
                | _ -> None)
            | _ -> None)
        | _ -> None)
    | _ -> None

(* An element load [src[i]] in the body, optionally converted.
   Returns the element value before any conversion and its type. *)
let elem_load defs lp i_slot src_slot (v : Mir.value) =
  let rec unwrap (v : Mir.value) =
    match def_of defs v with
    | Some { Mir.idesc = Mir.Convert (inner, _); _ } -> unwrap inner
    | _ -> v
  in
  let elem = unwrap v in
  match def_of defs elem with
  | Some { Mir.idesc = Mir.Load_ptr addr; _ } -> (
      match def_of defs addr with
      | Some { Mir.idesc = Mir.Index_addr (base, index); _ } -> (
          match (load_slot_of defs base, load_slot_of defs index) with
          | Some base_slot, Some index_slot
            when base_slot.Mir.sid = src_slot.Mir.sid
                 && index_slot.Mir.sid = i_slot.Mir.sid ->
              Some elem
          | _ -> None)
      | _ -> None)
  | _ -> None

let body_instrs_allowed lp allowed_store_slots =
  List.for_all
    (fun (i : Mir.instr) ->
      match i.Mir.idesc with
      | Mir.Alloca _ | Mir.Load _ | Mir.Slice_len _ | Mir.Bounds_check _
      | Mir.Index_addr _ | Mir.Load_ptr _ | Mir.Convert _ | Mir.Binary _
      | Mir.Const _ | Mir.Zero _ ->
          true
      | Mir.Store (slot, _) ->
          slot.Mir.sid = lp.i_slot.Mir.sid
          || List.mem slot.Mir.sid allowed_store_slots
      | Mir.Store_ptr _ -> allowed_store_slots = []
      | _ -> false)
    lp.body.Mir.binstrs

let recognize_sum defs fn lp =
  let adds =
    List.filter_map
      (fun (i : Mir.instr) ->
        match (i.Mir.idesc, i.Mir.iresult) with
        | Mir.Binary (Ast.Add, a, b, true), Some r -> Some (i, r, a, b)
        | _ -> None)
      lp.body.Mir.binstrs
  in
  match adds with
  | [ (add_instr, result, a, b) ] -> (
      let acc_and_elem =
        match (load_slot_of defs a, load_slot_of defs b) with
        | Some slot, _ -> Some (slot, b)
        | _, Some slot -> Some (slot, a)
        | _ -> None
      in
      match acc_and_elem with
      | Some (acc_slot, elem_v)
        when acc_slot.Mir.sty = i64_ty
             && body_instrs_allowed lp [ acc_slot.Mir.sid ]
             && List.exists
                  (fun (i : Mir.instr) ->
                    match i.Mir.idesc with
                    | Mir.Store (slot, v) ->
                        slot.Mir.sid = acc_slot.Mir.sid
                        && v.Mir.vid = result.Mir.vid
                    | _ -> false)
                  lp.body.Mir.binstrs
             && not
                  (List.exists
                     (fun (blk : Mir.block) ->
                       List.exists
                         (fun (i : Mir.instr) ->
                           match i.Mir.idesc with
                           | Mir.Addr_of slot -> slot.Mir.sid = acc_slot.Mir.sid
                           | _ -> false)
                         blk.Mir.binstrs)
                     fn.Mir.fblocks) -> (
          match elem_load defs lp lp.i_slot lp.src_slot elem_v with
          | Some elem when int_bits elem.Mir.vty <> None ->
              let _ = add_instr in
              Some
                (Sum
                   {
                     acc_slot;
                     elem_ty = elem.Mir.vty;
                     add_vid = result.Mir.vid;
                   })
          | _ -> None)
      | _ -> None)
  | _ -> None

let floor_div a b =
  let q = Int64.div a b in
  if Int64.rem a b <> 0L && a < 0L <> (b < 0L) then Int64.sub q 1L else q

let ceil_div a b =
  let q = Int64.div a b in
  if Int64.rem a b <> 0L && a < 0L = (b < 0L) then Int64.add q 1L else q

(* Safe input interval for an affine chain of checked operations
   applied in order. [None] when a coefficient is too large to
   reason about in Int64. *)
let affine_interval ops =
  let lo = ref Int64.min_int and hi = ref Int64.max_int in
  let a = ref 1L and b = ref 0L in
  let ok = ref true in
  let constrain ylo yhi =
    (* ylo <= a*x + b <= yhi, a <> 0 *)
    if !a > 0L then (
      lo := max !lo (ceil_div (Int64.sub ylo !b) !a);
      hi := min !hi (floor_div (Int64.sub yhi !b) !a))
    else if !a < 0L then (
      lo := max !lo (ceil_div (Int64.sub yhi !b) !a);
      hi := min !hi (floor_div (Int64.sub ylo !b) !a))
    else if !b < ylo || !b > yhi then ok := false
  in
  List.iter
    (fun (op, c) ->
      if !ok then
        match op with
        | Ast.Add ->
            (* y + c in range, saturating the side that cannot
               bind *)
            constrain
              (if c > 0L then Int64.min_int else Int64.sub Int64.min_int c)
              (if c < 0L then Int64.max_int else Int64.sub Int64.max_int c);
            b := Int64.add !b c
        | Ast.Sub ->
            if c = Int64.min_int then ok := false
            else (
              constrain
                (if c < 0L then Int64.min_int else Int64.add Int64.min_int c)
                (if c > 0L then Int64.max_int else Int64.add Int64.max_int c);
              b := Int64.sub !b c)
        | Ast.Mul ->
            if c = 0L then (
              a := 0L;
              b := 0L)
            else if
              Int64.abs !a > 4294967296L
              || Int64.abs c > 4294967296L
              || Int64.abs !b > 4294967296L
            then ok := false
            else (
              if c > 0L then
                constrain (ceil_div Int64.min_int c) (floor_div Int64.max_int c)
              else
                constrain (ceil_div Int64.max_int c) (floor_div Int64.min_int c);
              a := Int64.mul !a c;
              b := Int64.mul !b c)
        | _ -> ok := false)
    ops;
  if !ok && !lo <= !hi then Some (!lo, !hi) else None

let recognize_map defs lp =
  let stores =
    List.filter_map
      (fun (i : Mir.instr) ->
        match i.Mir.idesc with
        | Mir.Store_ptr (addr, value) -> Some (addr, value)
        | _ -> None)
      lp.body.Mir.binstrs
  in
  match stores with
  | [ (addr, value) ] when body_instrs_allowed lp [] -> (
      let dst_slot =
        match def_of defs addr with
        | Some { Mir.idesc = Mir.Index_addr (base, index); _ } -> (
            match (load_slot_of defs base, load_slot_of defs index) with
            | Some base_slot, Some index_slot
              when index_slot.Mir.sid = lp.i_slot.Mir.sid
                   && base_slot.Mir.sty = Hir.Ty_slice (i64_ty, false) ->
                Some base_slot
            | _ -> None)
        | _ -> None
      in
      (* Walk the checked affine chain back to the element load. *)
      let rec walk v ops vids =
        match def_of defs v with
        | Some
            {
              Mir.idesc =
                Mir.Binary (((Ast.Add | Ast.Sub | Ast.Mul) as op), x, y, true);
              _;
            } -> (
            match (const_of defs x, const_of defs y) with
            | None, Some c -> walk x ((op, c) :: ops) (v.Mir.vid :: vids)
            | Some c, None when op <> Ast.Sub ->
                walk y ((op, c) :: ops) (v.Mir.vid :: vids)
            | _ -> None)
        | _ -> Some (v, ops, vids)
      in
      match (dst_slot, walk value [] []) with
      | Some dst_slot, Some (elem_v, ops, op_vids)
        when ops <> [] && List.length ops <= 2 -> (
          match elem_load defs lp lp.i_slot lp.src_slot elem_v with
          | Some elem when elem.Mir.vty = i64_ty -> (
              match affine_interval ops with
              | Some (lo, hi) -> Some (Map { dst_slot; lo; hi; op_vids })
              | None -> None)
          | _ -> None)
      | _ -> None)
  | _ -> None

(* Clone the loop blocks with fresh value ids and block ids.
   Checked operations whose result vid is in [unwrap] become
   wrapping; the step increment becomes wrapping too (the index
   is below a length the proof bounded, or below [src.len] which
   cannot be [max_int] for a real slice... for the map shape the
   index only increments while below [src.len], and a slice
   length of [2^64-1] cannot exist, so [index + 1] cannot wrap
   on any iteration that runs). *)
let version_loop ctx fn lp shape =
  let unwrap, scan_range =
    match shape with
    | Sum { add_vid; elem_ty; _ } ->
        let scan =
          if int_bits elem_ty = Some 64 then
            Some (Int64.neg 1099511627776L, 1099511627776L)
          else None
        in
        ([ add_vid ], scan)
    | Map { op_vids; lo; hi; _ } -> (op_vids, Some (lo, hi))
  in
  let fast_bid, fast_blocks = clone_loop ctx lp unwrap in
  let flag_slot =
    let sid = ctx.next_sid in
    ctx.next_sid <- sid + 1;
    {
      Mir.sid;
      sname = "checked.ok";
      sty = bool_ty;
      sspan = ctx.span;
      sdepth = 0;
    }
  in
  (* The check block: compute the proof condition, branch to the
     scan (or straight to the fast loop) or the original loop. *)
  let cb = { ctx; instrs = [] } in
  let cond =
    match shape with
    | Sum { acc_slot; elem_ty; _ } ->
        let bits = Option.get (int_bits elem_ty) in
        let limit, shift =
          if bits = 64 then (4194304, 40) else (1073741824, 32)
        in
        let src = load_slot cb lp.src_slot in
        let len = slice_len cb src in
        let limit_v = const_usize cb limit in
        let len_ok = bin cb Ast.Le bool_ty len limit_v in
        let len_i64 =
          emit cb i64_ty "checked.len64" (Mir.Convert (len, i64_ty))
        in
        let shift_v = const_i64 cb (Int64.of_int shift) in
        let bound = bin cb Ast.Shl i64_ty len_i64 shift_v in
        let acc = load_slot cb acc_slot in
        let max_v = const_i64 cb Int64.max_int in
        let hi_lim = bin cb Ast.Sub_wrap i64_ty max_v bound in
        let min_v = const_i64 cb Int64.min_int in
        let lo_lim = bin cb Ast.Add_wrap i64_ty min_v bound in
        let acc_le = bin cb Ast.Le bool_ty acc hi_lim in
        let acc_ge = bin cb Ast.Ge bool_ty acc lo_lim in
        let acc_ok = bin cb Ast.And bool_ty acc_le acc_ge in
        bin cb Ast.And bool_ty len_ok acc_ok
    | Map { dst_slot; _ } ->
        let ptr_of slot =
          let slice = load_slot cb slot in
          let zero = const_usize cb 0 in
          let addr =
            emit cb (Hir.Ty_pointer i64_ty) "checked.base"
              (Mir.Index_addr (slice, zero))
          in
          let ptr =
            emit cb usize_ty "checked.ptr" (Mir.Convert (addr, usize_ty))
          in
          let len = slice_len cb slice in
          (ptr, len)
        in
        let dst_ptr, dst_len = ptr_of dst_slot in
        let src_ptr, src_len = ptr_of lp.src_slot in
        let eight = const_usize cb 8 in
        let dst_bytes = bin cb Ast.Mul_wrap usize_ty dst_len eight in
        let src_bytes = bin cb Ast.Mul_wrap usize_ty src_len eight in
        let dst_end = bin cb Ast.Add_wrap usize_ty dst_ptr dst_bytes in
        let src_end = bin cb Ast.Add_wrap usize_ty src_ptr src_bytes in
        let same = bin cb Ast.Eq bool_ty dst_ptr src_ptr in
        let dst_before = bin cb Ast.Le bool_ty dst_end src_ptr in
        let src_before = bin cb Ast.Le bool_ty src_end dst_ptr in
        let disjoint = bin cb Ast.Or bool_ty dst_before src_before in
        bin cb Ast.Or bool_ty same disjoint
  in
  let check_bid = fresh_bid ctx in
  let new_blocks, check_target =
    match scan_range with
    | None -> ([], fast_bid)
    | Some (lo, hi) ->
        let decide_bid = fresh_bid ctx in
        let scan_bid, scan = scan_blocks ctx lp flag_slot lo hi decide_bid in
        let db = { ctx; instrs = [] } in
        let zero = const_usize db 0 in
        emit_unit db (Mir.Store (lp.index_slot, zero));
        let flag = load_slot db flag_slot in
        let decide =
          block decide_bid "checked.decide" db.instrs
            (Mir.Branch (flag, fast_bid, [], lp.header.Mir.bid, [], false))
        in
        emit_unit cb (Mir.Store (flag_slot, cond));
        (scan @ [ decide ], scan_bid)
  in
  let check =
    block check_bid "checked.check" cb.instrs
      (Mir.Branch (cond, check_target, [], lp.header.Mir.bid, [], false))
  in
  let blocks =
    List.map
      (fun (b : Mir.block) ->
        if b.Mir.bid = lp.pred_bid then
          {
            b with
            Mir.bterm =
              { b.Mir.bterm with Mir.tdesc = Mir.Jump (check_bid, []) };
          }
        else b)
      fn.Mir.fblocks
  in
  {
    fn with
    Mir.fblocks = blocks @ (check :: new_blocks) @ fast_blocks;
    fslots = fn.Mir.fslots @ [ flag_slot ];
  }

let version_fn (fn : Mir.fn) =
  if not fn.Mir.fhas_body then fn
  else
    let rec go fn fuel =
      if fuel = 0 then fn
      else
        let defs = defs_of fn in
        let found =
          List.find_map
            (fun header ->
              match recognize_loop defs fn header with
              | None -> None
              | Some lp -> (
                  match recognize_sum defs fn lp with
                  | Some shape -> Some (lp, shape)
                  | None ->
                      Option.map
                        (fun shape -> (lp, shape))
                        (recognize_map defs lp)))
            fn.Mir.fblocks
        in
        match found with
        | None -> fn
        | Some (lp, shape) ->
            let max_vid =
              List.fold_left
                (fun m (b : Mir.block) ->
                  List.fold_left
                    (fun m (i : Mir.instr) ->
                      match i.Mir.iresult with
                      | Some r -> max m r.Mir.vid
                      | None -> m)
                    m b.Mir.binstrs)
                (List.fold_left
                   (fun m (p : Mir.value) -> max m p.Mir.vid)
                   0 fn.Mir.fparams)
                fn.Mir.fblocks
            in
            let ctx =
              {
                next_vid = max_vid + 1;
                next_bid =
                  1
                  + List.fold_left
                      (fun m (b : Mir.block) -> max m b.Mir.bid)
                      0 fn.Mir.fblocks;
                next_sid =
                  1
                  + List.fold_left
                      (fun m (s : Mir.slot) -> max m s.Mir.sid)
                      0 fn.Mir.fslots;
                span = lp.body.Mir.bterm.Mir.tspan;
              }
            in
            go (version_loop ctx fn lp shape) (fuel - 1)
    in
    go fn 16

let version (m : Mir.module_) =
  { m with Mir.mfns = List.map version_fn m.Mir.mfns }
