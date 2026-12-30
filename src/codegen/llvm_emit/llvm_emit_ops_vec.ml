open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value

let assign_typed st (result : Mir.value option) expr =
  match result with
  | None -> S.line st ("  " ^ expr)
  | Some r -> S.line st (Printf.sprintf "  %%v%d = %s" r.Mir.vid expr)

let assign st (result : Mir.value option) op =
  match result with
  | None -> ()
  | Some r ->
      if op = "%v" ^ string_of_int r.Mir.vid then ()
      else if not (String.contains op ' ') then
        st.S.aliases <- (r.Mir.vid, op) :: st.S.aliases
      else assign_typed st result op

let tsan_check st ptr_op is_write =
  if st.S.env.sanitize_thread then
    S.line st
      (Printf.sprintf "  call void @__va_tsan_access(ptr %s, i32 %d)" ptr_op
         (if is_write then 1 else 0))

(* Slice pointer and length, with the length widened to i64 so the
   bounds check below is exact for every offset type and target. *)
let slice_parts st (xs : Mir.value) =
  let ctx = st.S.env.ctx in
  let ll = T.llvm_ty ctx xs.Mir.vty in
  let ptr = S.fresh st in
  S.line st
    (Printf.sprintf "  %s = extractvalue %s %s, 0" ptr ll (S.operand st xs));
  let len = S.fresh st in
  S.line st
    (Printf.sprintf "  %s = extractvalue %s %s, 1" len ll (S.operand st xs));
  let len64 =
    V.convert st
      { xs with Mir.vty = Hir.Ty_int Hir.Usize }
      len (Hir.Ty_int Hir.I64)
  in
  (ptr, len64)

(* Bounds check for a vector slice access: [offset + lanes <= len],
   checked in every mode. The comparison is done as
   [len < lanes || offset > len - lanes] in unsigned i64, so a
   negative signed offset (sign-extended, hence huge unsigned) and an
   offset near the top of usize both panic instead of wrapping. *)
let check_bounds st unwind offset lanes len64 =
  let ctx = st.S.env.ctx in
  let offset64 =
    V.convert st offset (S.operand st offset) (Hir.Ty_int Hir.I64)
  in
  let too_short = S.fresh st in
  S.line st (Printf.sprintf "  %s = icmp ult i64 %s, %d" too_short len64 lanes);
  let room = S.fresh st in
  S.line st (Printf.sprintf "  %s = sub i64 %s, %d" room len64 lanes);
  let past = S.fresh st in
  S.line st (Printf.sprintf "  %s = icmp ugt i64 %s, %s" past offset64 room);
  let bad = S.fresh st in
  S.line st (Printf.sprintf "  %s = or i1 %s, %s" bad too_short past);
  S.branch_on_with st bad unwind (fun () ->
      S.emit_panic_loc st;
      S.line st
        (Printf.sprintf
           "  call void @__va_panic_set_vec_bounds%s(i64 %s, i64 %d, i64 %s, \
            %s)"
           (if T.is_signed_int offset.Mir.vty then "_signed" else "")
           offset64 lanes len64 (S.fn_name_args st)));
  ignore ctx;
  offset64

let elem_ptr st base lane offset64 index =
  let ctx = st.S.env.ctx in
  let at = S.fresh st in
  S.line st (Printf.sprintf "  %s = add i64 %s, %d" at offset64 index);
  let bits = T.ptr_bits ctx in
  let at =
    if bits = 64 then at
    else
      let narrow = S.fresh st in
      S.line st (Printf.sprintf "  %s = trunc i64 %s to i%d" narrow at bits);
      narrow
  in
  let lane = if lane = Hir.Ty_bool then Hir.Ty_int Hir.U8 else lane in
  let ptr = S.fresh st in
  S.line st
    (Printf.sprintf "  %s = getelementptr %s, ptr %s, i%d %s" ptr
       (T.llvm_ty ctx lane) base bits at);
  ptr

let vec_load st result ty_arg xs offset unwind =
  let ctx = st.S.env.ctx in
  match ty_arg with
  | Some (Hir.Ty_vec (lane, lanes) as vty) ->
      let base, len64 = slice_parts st xs in
      let offset64 = check_bounds st unwind offset lanes len64 in
      let start = elem_ptr st base lane offset64 0 in
      tsan_check st start false;
      if lane = Hir.Ty_bool then (
        (* Gather: scalar bool is one byte, the mask is packed bits. *)
        let acc = ref "zeroinitializer" in
        for i = 0 to lanes - 1 do
          let ptr = elem_ptr st base (Hir.Ty_int Hir.U8) offset64 i in
          let byte = S.fresh st in
          S.line st (Printf.sprintf "  %s = load i8, ptr %s, align 1" byte ptr);
          let bit = S.fresh st in
          S.line st (Printf.sprintf "  %s = icmp ne i8 %s, 0" bit byte);
          let next = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = insertelement %s %s, i1 %s, i32 %d" next
               (T.llvm_ty ctx vty) !acc bit i);
          acc := next
        done;
        assign st result !acc)
      else
        (* Align 1: an unaligned offset is defined behavior. *)
        assign_typed st result
          (Printf.sprintf "load %s, ptr %s, align 1" (T.llvm_ty ctx vty) start)
  | _ -> (
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())

let vec_store st xs offset v unwind =
  let ctx = st.S.env.ctx in
  match v.Mir.vty with
  | Hir.Ty_vec (lane, lanes) ->
      let base, len64 = slice_parts st xs in
      let offset64 = check_bounds st unwind offset lanes len64 in
      let start = elem_ptr st base lane offset64 0 in
      tsan_check st start true;
      if lane = Hir.Ty_bool then
        (* Scatter: write exactly 0 or 1 bytes. *)
        for i = 0 to lanes - 1 do
          let bit = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = extractelement %s %s, i32 %d" bit
               (T.llvm_ty ctx v.Mir.vty) (S.operand st v) i);
          let byte = S.fresh st in
          S.line st (Printf.sprintf "  %s = zext i1 %s to i8" byte bit);
          let ptr = elem_ptr st base (Hir.Ty_int Hir.U8) offset64 i in
          S.line st (Printf.sprintf "  store i8 %s, ptr %s, align 1" byte ptr)
        done
      else
        S.line st
          (Printf.sprintf "  store %s %s, ptr %s, align 1"
             (T.llvm_ty ctx v.Mir.vty) (S.operand st v) start)
  | _ -> ()

let shuffle st result field a b =
  let ctx = st.S.env.ctx in
  match (result, field) with
  | Some r, Some mask ->
      let indices =
        List.filter_map int_of_string_opt (String.split_on_char ',' mask)
      in
      let m = List.length indices in
      let in_ll = T.llvm_ty ctx a.Mir.vty in
      let out_ll = T.llvm_ty ctx r.Mir.vty in
      (* A -1 lane is a zero lane, never poison: shuffle a placeholder
         lane into it, then blend zero over it. *)
      let mask_text =
        "<"
        ^ String.concat ", "
            (List.map (fun i -> "i32 " ^ string_of_int (max i 0)) indices)
        ^ ">"
      in
      let shuffled = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = shufflevector %s %s, %s %s, <%d x i32> %s"
           shuffled in_ll (S.operand st a) in_ll (S.operand st b) m mask_text);
      if List.exists (fun i -> i < 0) indices then
        let zero_mask =
          "<"
          ^ String.concat ", "
              (List.map
                 (fun i -> "i1 " ^ if i < 0 then "true" else "false")
                 indices)
          ^ ">"
        in
        assign_typed st result
          (Printf.sprintf "select <%d x i1> %s, %s zeroinitializer, %s %s" m
             zero_mask out_ll out_ll shuffled)
      else assign st result shuffled
  | _ -> (
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())

let select st result mask a b =
  let ctx = st.S.env.ctx in
  match mask.Mir.vty with
  | Hir.Ty_vec (_, n) ->
      assign_typed st result
        (Printf.sprintf "select <%d x i1> %s, %s %s, %s %s" n
           (S.operand st mask) (T.llvm_ty ctx a.Mir.vty) (S.operand st a)
           (T.llvm_ty ctx b.Mir.vty) (S.operand st b))
  | _ -> (
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())

(* One node of a reduction tree. Integer add/mul nodes are checked
   except in release-fast, where they wrap, exactly like scalar
   arithmetic in each mode. Float min/max use the LLVM minimum and
   maximum intrinsics, which propagate NaN and order -0 below +0. *)
let reduce_node st unwind name lane a b =
  let ctx = st.S.env.ctx in
  let ll = T.llvm_ty ctx lane in
  let plain op =
    let r = S.fresh st in
    S.line st (Printf.sprintf "  %s = %s %s %s, %s" r op ll a b);
    r
  in
  match name with
  | "reduce_add" | "reduce_mul" ->
      if T.is_float lane then
        plain (if name = "reduce_add" then "fadd" else "fmul")
      else if ctx.target.Va_base.Target.optimize = Va_base.Target.Release_fast
      then plain (if name = "reduce_add" then "add" else "mul")
      else
        let intr =
          Printf.sprintf "llvm.%s%s.with.overflow.%s"
            (if T.is_signed_int lane then "s" else "u")
            (if name = "reduce_add" then "add" else "mul")
            ll
        in
        let pair = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = call { %s, i1 } @%s(%s %s, %s %s)" pair ll
             intr ll a ll b);
        let ov = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = extractvalue { %s, i1 } %s, 1" ov ll pair);
        S.branch_on st ov unwind "integer overflow";
        let r = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = extractvalue { %s, i1 } %s, 0" r ll pair);
        r
  | "reduce_min" | "reduce_max" ->
      if T.is_float lane then (
        let intr =
          (if name = "reduce_min" then "llvm.minimum." else "llvm.maximum.")
          ^ ll
        in
        let r = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = call %s @%s(%s %s, %s %s)" r ll intr ll a ll b);
        r)
      else
        let signed = T.is_signed_int lane in
        let cmp =
          match (name, signed) with
          | "reduce_min", true -> "slt"
          | "reduce_min", false -> "ult"
          | _, true -> "sgt"
          | _, false -> "ugt"
        in
        let cond = S.fresh st in
        S.line st (Printf.sprintf "  %s = icmp %s %s %s, %s" cond cmp ll a b);
        let r = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = select i1 %s, %s %s, %s %s" r cond ll a ll b);
        r
  | "reduce_and" -> plain "and"
  | "reduce_or" -> plain "or"
  | _ -> plain "xor"

(* Fixed pairwise tree: adjacent pairs combine level by level, an odd
   last element carries to the next level. This order is the
   semantics in every mode; there is no reassociation freedom. *)
let reduce st result name v unwind =
  let ctx = st.S.env.ctx in
  match v.Mir.vty with
  | Hir.Ty_vec (lane, lanes) ->
      let lane_ll = T.llvm_ty ctx lane in
      let vec_ll = T.llvm_ty ctx v.Mir.vty in
      let extracted =
        List.init lanes (fun i ->
            let r = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = extractelement %s %s, i32 %d" r vec_ll
                 (S.operand st v) i);
            r)
      in
      let rec level = function
        | [ single ] -> single
        | values ->
            let rec pairs acc = function
              | a :: b :: rest ->
                  pairs (reduce_node st unwind name lane a b :: acc) rest
              | [ last ] -> List.rev (last :: acc)
              | [] -> List.rev acc
            in
            level (pairs [] values)
      in
      ignore lane_ll;
      assign st result (level extracted)
  | _ -> (
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())

let intrinsic st result name ty_arg field args unwind =
  match (name, args) with
  | "vec_load", [ xs; offset ] -> vec_load st result ty_arg xs offset unwind
  | "vec_store", [ xs; offset; v ] -> vec_store st xs offset v unwind
  | "shuffle", [ a; b ] -> shuffle st result field a b
  | "select", [ mask; a; b ] -> select st result mask a b
  | ( ( "reduce_add" | "reduce_mul" | "reduce_min" | "reduce_max" | "reduce_and"
      | "reduce_or" | "reduce_xor" ),
      [ v ] ) ->
      reduce st result name v unwind
  | _ -> (
      match result with
      | Some r -> assign st result (T.zero st.S.env.ctx r.Mir.vty)
      | None -> ())
