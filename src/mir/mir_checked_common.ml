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

let i64_ty = Hir.Ty_int Hir.I64
let usize_ty = Hir.Ty_int Hir.Usize
let bool_ty = Hir.Ty_bool

type ctx = {
  mutable next_vid : int;
  mutable next_bid : int;
  mutable next_sid : int;
  span : Va_base.Span.t;
}

let fresh_value ctx ty name =
  let vid = ctx.next_vid in
  ctx.next_vid <- vid + 1;
  {
    Mir.vid;
    vname = name;
    vty = ty;
    vspan = ctx.span;
    vprov = Mir.Prov_unknown;
  }

let fresh_bid ctx =
  let bid = ctx.next_bid in
  ctx.next_bid <- bid + 1;
  bid

let instr result desc span =
  { Mir.iresult = result; idesc = desc; ispan = span; iunwind = None }

(* A small builder for generated blocks. *)
type builder = { ctx : ctx; mutable instrs : Mir.instr list }

let emit b ty name desc =
  let v = fresh_value b.ctx ty name in
  b.instrs <- instr (Some v) desc b.ctx.span :: b.instrs;
  v

let emit_unit b desc = b.instrs <- instr None desc b.ctx.span :: b.instrs

let const_i64 b n =
  emit b i64_ty "checked.const" (Mir.Const (Hir.Lit_int, Int64.to_string n))

let const_usize b n =
  emit b usize_ty "checked.const" (Mir.Const (Hir.Lit_int, string_of_int n))

let const_bool b v =
  emit b bool_ty "checked.const"
    (Mir.Const (Hir.Lit_bool, if v then "true" else "false"))

let bin b op ty a c = emit b ty "checked.bin" (Mir.Binary (op, a, c, false))
let load_slot b slot = emit b slot.Mir.sty "checked.load" (Mir.Load slot)
let slice_len b slice = emit b usize_ty "checked.len" (Mir.Slice_len slice)

let block bid name instrs term =
  {
    Mir.bid;
    bname = name;
    bparams = [];
    binstrs = List.rev instrs;
    bterm = { Mir.tdesc = term; tspan = Va_base.Span.dummy };
  }

let defs_of (fn : Mir.fn) =
  List.concat_map
    (fun (b : Mir.block) ->
      List.filter_map
        (fun (i : Mir.instr) ->
          Option.map (fun (r : Mir.value) -> (r.Mir.vid, i)) i.Mir.iresult)
        b.Mir.binstrs)
    fn.Mir.fblocks

let def_of defs (v : Mir.value) = List.assoc_opt v.Mir.vid defs

let load_slot_of defs (v : Mir.value) =
  match def_of defs v with
  | Some { Mir.idesc = Mir.Load slot; _ } -> Some slot
  | _ -> None

let const_of defs (v : Mir.value) =
  match def_of defs v with
  | Some { Mir.idesc = Mir.Const (Hir.Lit_int, text); _ } ->
      Int64.of_string_opt (String.concat "" (String.split_on_char '_' text))
  | _ -> None

type loop = {
  header : Mir.block;
  body : Mir.block;
  step : Mir.block;
  exit_bid : int;
  pred_bid : int;
  index_slot : Mir.slot;
  src_slot : Mir.slot;
  i_slot : Mir.slot;
}

(* Recognize the plain for-range lowering:
   header branches on [index < src.len] to body/exit, body jumps
   to step, step increments the index and jumps to header, and a
   single predecessor jumps into the header after storing 0 into
   the index slot. *)
type shape =
  | Sum of { acc_slot : Mir.slot; elem_ty : Hir.ty; add_vid : int }
  | Map of {
      dst_slot : Mir.slot;
      lo : Int64.t;
      hi : Int64.t;
      op_vids : int list;
    }

let int_bits = function
  | Hir.Ty_int Hir.I8 | Hir.Ty_int Hir.U8 -> Some 8
  | Hir.Ty_int Hir.I16 | Hir.Ty_int Hir.U16 -> Some 16
  | Hir.Ty_int Hir.I32 | Hir.Ty_int Hir.U32 -> Some 32
  | Hir.Ty_int Hir.I64 | Hir.Ty_int Hir.U64 -> Some 64
  | _ -> None
