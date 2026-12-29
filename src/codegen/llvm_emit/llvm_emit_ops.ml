open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value
module Ast = Va_syntax.Ast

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
        (* SSA names, constants and globals are all valid operands. *)
        st.S.aliases <- (r.Mir.vid, op) :: st.S.aliases
      else assign_typed st result op

let checked_arith st result op a b checked unwind =
  let ctx = st.S.env.ctx in
  let ty = a.Mir.vty in
  let ll = T.llvm_ty ctx ty in
  let signed = T.is_signed_int ty in
  let aop = S.operand st a and bop = S.operand st b in
  let plain name =
    assign_typed st result (Printf.sprintf "%s %s %s, %s" name ll aop bop)
  in
  let overflow name =
    if not checked then plain name
    else
      let intr =
        Printf.sprintf "llvm.%s%s.with.overflow.%s"
          (if signed then "s" else "u")
          name ll
      in
      let pair = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call { %s, i1 } @%s(%s %s, %s %s)" pair ll intr
           ll aop ll bop);
      let ov = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { %s, i1 } %s, 1" ov ll pair);
      S.branch_on st ov unwind "integer overflow";
      assign_typed st result
        (Printf.sprintf "extractvalue { %s, i1 } %s, 0" ll pair)
  in
  let saturating name =
    let intr =
      Printf.sprintf "llvm.%s%s.sat.%s" (if signed then "s" else "u") name ll
    in
    assign_typed st result
      (Printf.sprintf "call %s @%s(%s %s, %s %s)" ll intr ll aop ll bop)
  in
  let div_rem is_div =
    let zero_c = S.fresh st in
    S.line st (Printf.sprintf "  %s = icmp eq %s %s, 0" zero_c ll bop);
    S.branch_on st zero_c unwind "division by zero";
    if signed then (
      let bits = Option.value (T.int_bits ctx ty) ~default:64 in
      let min_v =
        if bits >= 64 then "-9223372036854775808"
        else string_of_int (-(1 lsl (bits - 1)))
      in
      let is_min = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq %s %s, %s" is_min ll aop min_v);
      let is_neg1 = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq %s %s, -1" is_neg1 ll bop);
      let bad = S.fresh st in
      S.line st (Printf.sprintf "  %s = and i1 %s, %s" bad is_min is_neg1);
      S.branch_on st bad unwind "integer overflow");
    plain
      (match (is_div, signed) with
      | true, true -> "sdiv"
      | true, false -> "udiv"
      | false, true -> "srem"
      | false, false -> "urem")
  in
  let shift is_left =
    (* Count traps in all modes (D-SAF-2). *)
    let bits = Option.value (T.int_bits ctx ty) ~default:64 in
    let b_ll = T.llvm_ty ctx b.Mir.vty in
    let count = if b_ll = ll then bop else V.convert st b bop ty in
    let too_big = S.fresh st in
    S.line st (Printf.sprintf "  %s = icmp uge %s %s, %d" too_big ll count bits);
    S.branch_on st too_big unwind "shift count out of range";
    assign_typed st result
      (Printf.sprintf "%s %s %s, %s"
         (if is_left then "shl" else if signed then "ashr" else "lshr")
         ll aop count)
  in
  match op with
  | Ast.Add -> overflow "add"
  | Ast.Sub -> overflow "sub"
  | Ast.Mul -> overflow "mul"
  | Ast.Add_wrap -> plain "add"
  | Ast.Sub_wrap -> plain "sub"
  | Ast.Mul_wrap -> plain "mul"
  | Ast.Add_sat -> saturating "add"
  | Ast.Sub_sat -> saturating "sub"
  | Ast.Mul_sat -> saturating "mul"
  | Ast.Div -> div_rem true
  | Ast.Rem -> div_rem false
  | Ast.Shl -> shift true
  | Ast.Shr -> shift false
  | Ast.Bit_and -> plain "and"
  | Ast.Bit_xor -> plain "xor"
  | Ast.Bit_or -> plain "or"
  | Ast.And -> plain "and"
  | Ast.Or -> plain "or"
  | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge | Ast.Is_type ->
      assert false

let binary st result op a b checked unwind =
  let ctx = st.S.env.ctx in
  (* MIR literal operands may carry a narrower type than the result
     (e.g. slice length subtraction); normalise widths here. *)
  let a, b =
    match result with
    | Some r
      when T.int_bits ctx r.Mir.vty <> None
           && T.int_bits ctx a.Mir.vty <> None
           && T.int_bits ctx b.Mir.vty <> None
           && r.Mir.vty <> Hir.Ty_bool
           && (T.llvm_ty ctx a.Mir.vty <> T.llvm_ty ctx r.Mir.vty
              || T.llvm_ty ctx b.Mir.vty <> T.llvm_ty ctx r.Mir.vty) ->
        let aop = V.convert st a (S.operand st a) r.Mir.vty in
        let bop = V.convert st b (S.operand st b) r.Mir.vty in
        let fake vid op =
          st.S.aliases <- (vid, op) :: st.S.aliases;
          vid
        in
        ( { a with Mir.vty = r.Mir.vty; vid = fake (-100000 - a.Mir.vid) aop },
          { b with Mir.vty = r.Mir.vty; vid = fake (-200000 - b.Mir.vid) bop }
        )
    | Some _ | None -> (a, b)
  in
  match op with
  | Ast.Eq | Ast.Not_eq ->
      let aop = S.operand st a and bop = S.operand st b in
      let ll = T.llvm_ty ctx a.Mir.vty in
      if T.is_float a.Mir.vty then
        assign_typed st result
          (Printf.sprintf "fcmp %s %s %s, %s"
             (if op = Ast.Eq then "oeq" else "une")
             ll aop bop)
      else if
        T.int_bits ctx a.Mir.vty <> None
        || ll = "ptr"
        || (String.length ll > 1 && ll.[0] = 'i')
      then
        assign_typed st result
          (Printf.sprintf "icmp %s %s %s, %s"
             (if op = Ast.Eq then "eq" else "ne")
             ll aop bop)
      else assign st result (V.aggregate_eq st a aop bop (op = Ast.Not_eq))
  | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge ->
      let aop = S.operand st a and bop = S.operand st b in
      let ll = T.llvm_ty ctx a.Mir.vty in
      if T.is_float a.Mir.vty then
        assign_typed st result
          (Printf.sprintf "fcmp %s %s %s, %s"
             (match op with
             | Ast.Lt -> "olt"
             | Ast.Le -> "ole"
             | Ast.Gt -> "ogt"
             | Ast.Ge -> "oge"
             | Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Rem | Ast.Add_wrap
             | Ast.Sub_wrap | Ast.Mul_wrap | Ast.Add_sat | Ast.Sub_sat
             | Ast.Mul_sat | Ast.Shl | Ast.Shr | Ast.Bit_and | Ast.Bit_xor
             | Ast.Bit_or | Ast.Eq | Ast.Not_eq | Ast.And | Ast.Or | Ast.Is_type
               ->
                 "olt")
             ll aop bop)
      else
        let signed = T.is_signed_int a.Mir.vty in
        assign_typed st result
          (Printf.sprintf "icmp %s %s %s, %s"
             (match (op, signed) with
             | Ast.Lt, true -> "slt"
             | Ast.Lt, false -> "ult"
             | Ast.Le, true -> "sle"
             | Ast.Le, false -> "ule"
             | Ast.Gt, true -> "sgt"
             | Ast.Gt, false -> "ugt"
             | Ast.Ge, true -> "sge"
             | Ast.Ge, false -> "uge"
             | _ -> "slt")
             ll aop bop)
  | Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Rem | Ast.Add_wrap
  | Ast.Sub_wrap | Ast.Mul_wrap | Ast.Add_sat | Ast.Sub_sat | Ast.Mul_sat
  | Ast.Shl | Ast.Shr | Ast.Bit_and | Ast.Bit_xor | Ast.Bit_or | Ast.And
  | Ast.Or | Ast.Is_type ->
      if T.is_float a.Mir.vty then
        let ll = T.llvm_ty ctx a.Mir.vty in
        assign_typed st result
          (Printf.sprintf "%s %s %s, %s"
             (match op with
             | Ast.Add | Ast.Add_wrap | Ast.Add_sat -> "fadd"
             | Ast.Sub | Ast.Sub_wrap | Ast.Sub_sat -> "fsub"
             | Ast.Mul | Ast.Mul_wrap | Ast.Mul_sat -> "fmul"
             | Ast.Div -> "fdiv"
             | Ast.Rem -> "frem"
             | Ast.Shl | Ast.Shr | Ast.Bit_and | Ast.Bit_xor | Ast.Bit_or
             | Ast.And | Ast.Or | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt
             | Ast.Ge | Ast.Is_type ->
                 "fadd")
             ll (S.operand st a) (S.operand st b))
      else checked_arith st result op a b checked unwind

let intrinsic st result name ty_arg field args unwind =
  let ctx = st.S.env.ctx in
  let bits = T.ptr_bits ctx in
  match (name, args, result) with
  | "int_cast", [ a ], Some r ->
      assign st result
        (V.convert_checked_int st a (S.operand st a) r.Mir.vty unwind)
  | "truncate", [ a ], Some r ->
      assign st result (V.convert st a (S.operand st a) r.Mir.vty)
  | "bit_cast", [ a ], Some r ->
      let slot = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx a.Mir.vty));
      S.line st
        (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx a.Mir.vty)
           (S.operand st a) slot);
      assign_typed st result
        (Printf.sprintf "load %s, ptr %s" (T.llvm_ty ctx r.Mir.vty) slot)
  | "ptr_cast", [ a ], Some r ->
      assign st result (V.convert st a (S.operand st a) r.Mir.vty)
  | ("byte_swap" | "clz" | "ctz" | "pop_count"), [ a ], Some _ ->
      let ll = T.llvm_ty ctx a.Mir.vty in
      let intr =
        match name with
        | "byte_swap" -> "llvm.bswap." ^ ll
        | "clz" -> "llvm.ctlz." ^ ll
        | "ctz" -> "llvm.cttz." ^ ll
        | _ -> "llvm.ctpop." ^ ll
      in
      if name = "clz" || name = "ctz" then
        assign_typed st result
          (Printf.sprintf "call %s @%s(%s %s, i1 false)" ll intr ll
             (S.operand st a))
      else
        assign_typed st result
          (Printf.sprintf "call %s @%s(%s %s)" ll intr ll (S.operand st a))
  | ("rotate_left" | "rotate_right"), [ a; n ], Some _ ->
      let ll = T.llvm_ty ctx a.Mir.vty in
      let intr =
        (if name = "rotate_left" then "llvm.fshl." else "llvm.fshr.") ^ ll
      in
      assign_typed st result
        (Printf.sprintf "call %s @%s(%s %s, %s %s, %s %s)" ll intr ll
           (S.operand st a) ll (S.operand st a) ll
           (V.convert st n (S.operand st n) a.Mir.vty))
  | "align_cast", [ a ], Some r ->
      assign st result (V.convert st a (S.operand st a) r.Mir.vty)
  | "unaligned_load", [ a ], Some r ->
      assign_typed st result
        (Printf.sprintf "load %s, ptr %s, align 1" (T.llvm_ty ctx r.Mir.vty)
           (S.operand st a))
  | "unaligned_store", [ a; v ], _ ->
      S.line st
        (Printf.sprintf "  store %s %s, ptr %s, align 1"
           (T.llvm_ty ctx v.Mir.vty) (S.operand st v) (S.operand st a))
  | "unchecked_index", [ a; i ], Some r ->
      let elem_ll = T.llvm_ty ctx r.Mir.vty in
      let base =
        match a.Mir.vty with
        | Hir.Ty_slice _ | Hir.Ty_str ->
            let b = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = extractvalue %s %s, 0" b
                 (T.llvm_ty ctx a.Mir.vty) (S.operand st a));
            b
        | _ -> S.operand st a
      in
      let ptr = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 %s" ptr elem_ll
           base
           (V.convert st i (S.operand st i) (Hir.Ty_int Hir.I64)));
      assign_typed st result (Printf.sprintf "load %s, ptr %s" elem_ll ptr)
  | "volatile_load", [ a ], Some r ->
      assign_typed st result
        (Printf.sprintf "load volatile %s, ptr %s" (T.llvm_ty ctx r.Mir.vty)
           (S.operand st a))
  | "volatile_store", [ a; v ], _ ->
      S.line st
        (Printf.sprintf "  store volatile %s %s, ptr %s"
           (T.llvm_ty ctx v.Mir.vty) (S.operand st v) (S.operand st a))
  | "is_error", [ a ], Some _ ->
      let tag = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" tag
           (T.llvm_ty ctx a.Mir.vty) (S.operand st a));
      assign_typed st result (Printf.sprintf "icmp ne i32 %s, 0" tag)
  | ("size_of" | "align_of" | "offset_of"), _, Some r ->
      let value =
        match (name, ty_arg, field) with
        | "size_of", Some t, _ -> fst (T.size_align ctx t)
        | "align_of", Some t, _ -> snd (T.size_align ctx t)
        | "offset_of", Some t, Some f ->
            Option.value (T.field_offset ctx t f) ~default:0
        | _ -> 0
      in
      ignore bits;
      assign st result
        (V.convert st
           { r with Mir.vty = Hir.Ty_int Hir.Usize }
           (string_of_int value) r.Mir.vty)
  | "type_info", _, Some r ->
      let size, align =
        match ty_arg with Some t -> T.size_align ctx t | None -> (0, 0)
      in
      let ll = T.llvm_ty ctx r.Mir.vty in
      let step1 = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = insertvalue %s zeroinitializer, i%d %d, 0" step1
           ll bits size);
      assign_typed st result
        (Printf.sprintf "insertvalue %s %s, i%d %d, 1" ll step1 bits align)
  | "fmt_str", [ fd; v ], Some _ ->
      let ll = T.llvm_ty ctx v.Mir.vty in
      let ptr = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" ptr ll (S.operand st v));
      let len = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 1" len ll (S.operand st v));
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_str(i32 %s, ptr %s, i%d %s)"
           (S.operand st fd) ptr bits len)
  | ("fmt_i64" | "fmt_u64"), fd :: v :: spec, Some _ ->
      let vll = if name = "fmt_i64" then "i64" else "i64" in
      assign_typed st result
        (Printf.sprintf "call i32 @__va_%s(i32 %s, %s %s, %s)" name
           (S.operand st fd) vll (S.operand st v)
           (String.concat ", "
              (List.map (fun a -> "i32 " ^ S.operand st a) spec)))
  | "fmt_f64", [ fd; v; precision ], Some _ ->
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_f64(i32 %s, double %s, i32 %s)"
           (S.operand st fd) (S.operand st v) (S.operand st precision))
  | "fmt_bool", [ fd; v ], Some _ ->
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_bool(i32 %s, i1 %s)"
           (S.operand st fd) (S.operand st v))
  | "fmt_char", [ fd; v ], Some _ ->
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_char(i32 %s, i32 %s)"
           (S.operand st fd)
           (V.convert st v (S.operand st v) (Hir.Ty_int Hir.I32)))
  | "fmt_result", [ status ], Some r ->
      let ll = T.llvm_ty ctx r.Mir.vty in
      assign_typed st result
        (Printf.sprintf "insertvalue %s zeroinitializer, i32 %s, 0" ll
           (S.operand st status))
  | "fmt_result_usize", [ status; len ], Some r ->
      let ll = T.llvm_ty ctx r.Mir.vty in
      let step = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = insertvalue %s zeroinitializer, i32 %s, 0" step
           ll (S.operand st status));
      assign_typed st result
        (Printf.sprintf "insertvalue %s %s, i%d %s, 1" ll step bits
           (S.operand st len))
  | _ -> (
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())
