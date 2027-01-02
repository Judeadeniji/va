open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value
module Abi = Llvm_emit_abi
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
  let vec_n = match ty with Hir.Ty_vec (_, n) -> Some n | _ -> None in
  let mask_ll =
    match vec_n with Some n -> Printf.sprintf "<%d x i1>" n | None -> "i1"
  in
  let reduce_mask mask =
    match vec_n with
    | None -> mask
    | Some n ->
        let r = S.fresh st in
        S.line st
          (Printf.sprintf
             "  %s = call i1 @llvm.vector.reduce.or.v%di1(<%d x i1> %s)" r n n
             mask);
        r
  in
  let splat_const text =
    match (ty, vec_n) with
    | Hir.Ty_vec (lane, n), Some _ ->
        "<"
        ^ String.concat ", "
            (List.init n (fun _ -> T.llvm_ty ctx lane ^ " " ^ text))
        ^ ">"
    | _ -> text
  in
  let overflow name =
    if not checked then plain name
    else
      let intr =
        Printf.sprintf "llvm.%s%s.with.overflow.%s"
          (if signed then "s" else "u")
          name (T.mangled ctx ty)
      in
      let pair = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call { %s, %s } @%s(%s %s, %s %s)" pair ll
           mask_ll intr ll aop ll bop);
      let ov = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { %s, %s } %s, 1" ov ll mask_ll
           pair);
      S.branch_on st (reduce_mask ov) unwind "integer overflow";
      assign_typed st result
        (Printf.sprintf "extractvalue { %s, %s } %s, 0" ll mask_ll pair)
  in
  let saturating name =
    if name = "mul" then (
      (* LLVM has no saturating-multiply intrinsic; clamp on overflow. *)
      let intr =
        Printf.sprintf "llvm.%s%s.with.overflow.%s"
          (if signed then "s" else "u")
          "mul" (T.mangled ctx ty)
      in
      let pair = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call { %s, %s } @%s(%s %s, %s %s)" pair ll
           mask_ll intr ll aop ll bop);
      let prod = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { %s, %s } %s, 0" prod ll mask_ll
           pair);
      let ov = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue { %s, %s } %s, 1" ov ll mask_ll
           pair);
      let lane_ty = match ty with Hir.Ty_vec (lane, _) -> lane | _ -> ty in
      let bits = Option.value (T.int_bits ctx lane_ty) ~default:64 in
      let max_v, min_v =
        if signed then
          if bits >= 64 then ("9223372036854775807", "-9223372036854775808")
          else
            ( string_of_int ((1 lsl (bits - 1)) - 1),
              string_of_int (-(1 lsl (bits - 1))) )
        else if bits >= 64 then ("-1", "0")
        else (string_of_int ((1 lsl bits) - 1), "0")
      in
      let clamp =
        if signed then (
          let sign = S.fresh st in
          S.line st (Printf.sprintf "  %s = xor %s %s, %s" sign ll aop bop);
          let neg = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = icmp slt %s %s, %s" neg ll sign
               (splat_const "0"));
          let r = S.fresh st in
          S.line st
            (Printf.sprintf "  %s = select %s %s, %s %s, %s %s" r mask_ll neg ll
               (splat_const min_v) ll (splat_const max_v));
          r)
        else splat_const max_v
      in
      assign_typed st result
        (Printf.sprintf "select %s %s, %s %s, %s %s" mask_ll ov ll clamp ll prod))
    else
      let intr =
        Printf.sprintf "llvm.%s%s.sat.%s"
          (if signed then "s" else "u")
          name (T.mangled ctx ty)
      in
      assign_typed st result
        (Printf.sprintf "call %s @%s(%s %s, %s %s)" ll intr ll aop ll bop)
  in
  let div_rem is_div =
    let zero_c = S.fresh st in
    S.line st
      (Printf.sprintf "  %s = icmp eq %s %s, %s" zero_c ll bop (splat_const "0"));
    S.branch_on st (reduce_mask zero_c) unwind "division by zero";
    if signed then (
      let lane_ty = match ty with Hir.Ty_vec (lane, _) -> lane | _ -> ty in
      let bits = Option.value (T.int_bits ctx lane_ty) ~default:64 in
      let min_v =
        if bits >= 64 then "-9223372036854775808"
        else string_of_int (-(1 lsl (bits - 1)))
      in
      let is_min = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = icmp eq %s %s, %s" is_min ll aop
           (splat_const min_v));
      let is_neg1 = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = icmp eq %s %s, %s" is_neg1 ll bop
           (splat_const "-1"));
      let bad = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = and %s %s, %s" bad mask_ll is_min is_neg1);
      S.branch_on st (reduce_mask bad) unwind "integer overflow");
    plain
      (match (is_div, signed) with
      | true, true -> "sdiv"
      | true, false -> "udiv"
      | false, true -> "srem"
      | false, false -> "urem")
  in
  let shift is_left =
    (* Count traps in all modes (D-SAF-2). *)
    let lane_ty = match ty with Hir.Ty_vec (lane, _) -> lane | _ -> ty in
    let bits = Option.value (T.int_bits ctx lane_ty) ~default:64 in
    let b_ll = T.llvm_ty ctx b.Mir.vty in
    let count =
      if b_ll = ll then bop
      else
        match ty with
        | Hir.Ty_vec (lane, n) ->
            let scalar = V.convert st b bop lane in
            let ins = S.fresh st in
            S.line st
              (Printf.sprintf
                 "  %s = insertelement %s zeroinitializer, %s %s, i32 0" ins ll
                 (T.llvm_ty ctx lane) scalar);
            let r = S.fresh st in
            S.line st
              (Printf.sprintf
                 "  %s = shufflevector %s %s, %s zeroinitializer, <%d x i32> \
                  zeroinitializer"
                 r ll ins ll n);
            r
        | _ -> V.convert st b bop ty
    in
    let too_big = S.fresh st in
    S.line st
      (Printf.sprintf "  %s = icmp uge %s %s, %s" too_big ll count
         (splat_const (string_of_int bits)));
    S.branch_on st (reduce_mask too_big) unwind "shift count out of range";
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
        || (match a.Mir.vty with Hir.Ty_vec _ -> true | _ -> false)
        || ll = "ptr"
        || (String.length ll > 1 && ll.[0] = 'i')
      then
        assign_typed st result
          (Printf.sprintf "icmp %s %s %s, %s"
             (if op = Ast.Eq then "eq" else "ne")
             ll aop bop)
      else assign st result (V.aggregate_eq st a b aop bop (op = Ast.Not_eq))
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

let base_name_of_path path =
  match List.rev path with
  | last :: _ -> (
      match String.index_opt last '$' with
      | Some i -> String.sub last 0 i
      | None -> last)
  | [] -> ""

let annotated_decl_of ctx ty =
  match ty with
  | Hir.Ty_named path ->
      let base = base_name_of_path path in
      let identity = match path with id :: _ -> id | [] -> "" in
      (* A generic instantiation reached through another generic
         body carries only its mangled name ([List$<digest>$i32]),
         and a user type named in the main module may carry only its
         plain name, with no module identity segment. The finisher names of
         every declaration with that base name are then candidates;
         the finisher function itself is still selected by exact
         receiver type, so a same-named type from another module
         cannot be finished by the wrong function. *)
      let single_segment = match path with [ _ ] -> true | _ -> false in
      if single_segment then
        match
          List.filter
            (fun (d : Hir.must_consume_decl) ->
              match d.mc_path with
              | [ _; decl_name ] -> decl_name = base
              | _ -> false)
            ctx.T.mc
        with
        | [] -> None
        | first :: rest ->
            Some
              {
                first with
                Hir.mc_finishers =
                  List.sort_uniq compare
                    (List.concat_map
                       (fun (d : Hir.must_consume_decl) -> d.mc_finishers)
                       (first :: rest));
              }
      else
        List.find_opt
          (fun (d : Hir.must_consume_decl) ->
            match d.mc_path with
            | [ decl_module; decl_name ] ->
                decl_name = base
                && (decl_module = identity
                   || List.exists
                        (fun pkg ->
                          Mir.identity_in_package pkg decl_module
                          && Mir.identity_in_package pkg identity)
                        [
                          "collections";
                          "sync";
                          "fs";
                          "process";
                          "backdrop";
                          "mem";
                          "testing";
                          "thread";
                        ])
            | _ -> false)
          ctx.T.mc
  | _ -> None

(* Drop a transferable value (decision 0088): sync handles decref and
   free at zero, JoinHandle detaches, CancelSource closes,
   OwnedBackdrop releases one ownership reference (only the final
   release cancels), aggregates recurse. An annotated must-consume
   value finishes through its own receiver-only finisher, which is
   how a container element that is itself a container, a string, a
   sync payload holder, or a user handle is finished exactly once
   by container teardown. A file closes its descriptor and a close
   error is discarded because the handle is consumed either way; a
   child is killed with SIGKILL and reaped, because waiting alone
   could block teardown forever on a child that never exits. Other
   values need no drop. *)
let rec emit_drop st ty op =
  let ctx = st.S.env.ctx in
  let extract idx field_ty =
    let v = S.fresh st in
    S.line st
      (Printf.sprintf "  %s = extractvalue %s %s, %d" v (T.llvm_ty ctx ty) op
         idx);
    ignore field_ty;
    v
  in
  let align_up n a = if a <= 1 then n else (n + a - 1) / a * a in

  let annotated_decl ty = annotated_decl_of ctx ty in
  let rec contains_drop seen ty =
    Mir.is_must_consume_ty_in ctx.T.decls ty
    || annotated_decl ty <> None
    ||
    match ty with
    | Hir.Ty_named path -> (
        (not (List.mem path seen))
        &&
        match Mir.decl_fields_reexport ctx.T.decls path with
        | Some tys -> List.exists (contains_drop (path :: seen)) tys
        | None -> false)
    | Hir.Ty_optional inner
    | Hir.Ty_array (_, inner)
    | Hir.Ty_vec (inner, _)
    | Hir.Ty_range inner
    | Hir.Ty_error_union (inner, _) ->
        contains_drop seen inner
    | Hir.Ty_tuple members | Hir.Ty_union members ->
        List.exists (contains_drop seen) members
    | Hir.Ty_record fields ->
        List.exists (fun (_, t, _) -> contains_drop seen t) fields
    | _ -> false
  in
  (* The receiver-only finisher for an annotated type, as a function
     in this program. Generic finishers reach the program because
     checking a [@drop_value] of the element type instantiates the
     finisher; concrete finishers are kept reachable by the
     annotation that names them. [deinit] is preferred when several
     finishers qualify, then declaration order. *)
  let finisher_fn ty =
    match annotated_decl ty with
    | None -> None
    | Some decl -> (
        let base =
          base_name_of_path (match ty with Hir.Ty_named p -> p | _ -> [])
        in
        let candidates =
          List.filter_map
            (fun (name, fn) ->
              let last =
                match List.rev (String.split_on_char '.' name) with
                | segment :: _ -> segment
                | [] -> name
              in
              match String.split_on_char '$' last with
              | owner :: method_name :: _
                when owner = base && List.mem method_name decl.mc_finishers -> (
                  match fn.Mir.fparams with
                  | [ param ] when param.Mir.vty = ty ->
                      Some (method_name, name, fn, false)
                  | [ param ] when param.Mir.vty = Hir.Ty_pointer ty ->
                      Some (method_name, name, fn, true)
                  | _ -> None)
              | _ -> None)
            st.S.env.S.local_fns
        in
        let rank (method_name, _, _, _) =
          if method_name = "deinit" then 0
          else
            1
            + Option.value ~default:99
                (List.find_index (fun f -> f = method_name) decl.mc_finishers)
        in
        match List.sort (fun a b -> compare (rank a) (rank b)) candidates with
        | best :: _ -> Some best
        | [] -> None)
  in
  let emit_finisher ty op =
    match finisher_fn ty with
    | None -> false
    | Some (_, name, fn, pointer_receiver) ->
        let arg =
          if pointer_receiver || Abi.is_large_internal ctx ty then (
            let slot = S.fresh st in
            S.line st
              (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx ty));
            S.line st
              (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx ty) op slot);
            "ptr " ^ slot)
          else Printf.sprintf "%s %s" (T.llvm_ty ctx ty) op
        in
        let symbol = T.fn_symbol name in
        (if Abi.is_large_internal ctx fn.Mir.fret then (
           let slot = S.fresh st in
           S.line st
             (Printf.sprintf "  %s = alloca %s" slot
                (T.llvm_ty ctx fn.Mir.fret));
           S.line st
             (Printf.sprintf "  call void @%s(ptr %s, %s)" symbol slot arg))
         else if fn.Mir.fret = Hir.Ty_void then
           S.line st (Printf.sprintf "  call void @%s(%s)" symbol arg)
         else
           let r = S.fresh st in
           S.line st
             (Printf.sprintf "  %s = call %s @%s(%s)" r
                (T.llvm_ty ctx fn.Mir.fret)
                symbol arg));
        true
  in
  (* Enum and union payloads live in a byte array after the tag:
     spill the value, then load and drop the active payload fields
     selected by tag. *)
  let drop_tagged payload_align cases =
    let slot = S.fresh st in
    S.line st (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx ty));
    S.line st
      (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx ty) op slot);
    let base = S.fresh st in
    S.line st
      (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %d" base slot
         (align_up 4 payload_align));
    let tag = extract 0 ty in
    List.iter
      (fun (idx, field_tys) ->
        if List.exists (contains_drop []) field_tys then (
          let cond = S.fresh st in
          S.line st (Printf.sprintf "  %s = icmp eq i32 %s, %d" cond tag idx);
          let drop_label = S.fresh_label st "drop_case" in
          let done_label = S.fresh_label st "drop_done" in
          S.line st
            (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" cond drop_label
               done_label);
          S.line st (drop_label ^ ":");
          let _, _ =
            List.fold_left
              (fun (off, ()) field_ty ->
                let size, align = T.size_align ctx field_ty in
                let off = align_up off align in
                let field_ptr = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = getelementptr i8, ptr %s, i64 %d"
                     field_ptr base off);
                let value = S.fresh st in
                S.line st
                  (Printf.sprintf "  %s = load %s, ptr %s, align 1" value
                     (T.llvm_ty ctx field_ty) field_ptr);
                emit_drop st field_ty value;
                (off + size, ()))
              (0, ()) field_tys
          in
          S.line st (Printf.sprintf "  br label %%%s" done_label);
          S.line st (done_label ^ ":");
          st.S.cur_label <- done_label))
      cases
  in
  match ty with
  | Hir.Ty_named _
    when Mir.is_package_ty "fs" "File" ty
         || Mir.is_package_ty "fs" "FileReader" ty
         || Mir.is_package_ty "fs" "FileWriter" ty ->
      let fd = extract 0 ty in
      let r = S.fresh st in
      S.line st (Printf.sprintf "  %s = call i64 @__va_host_close(i64 %s)" r fd)
  | Hir.Ty_named _ when Mir.is_package_ty "process" "Child" ty ->
      let pid = extract 0 ty in
      let r = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call i64 @__va_host_kill(i64 %s, i64 9)" r pid);
      let r = S.fresh st in
      S.line st (Printf.sprintf "  %s = call i64 @__va_host_wait(i64 %s)" r pid)
  | Hir.Ty_named _ when emit_finisher ty op -> ()
  | Hir.Ty_named path when Mir.is_sync_handle_ty ty ->
      let token = extract 0 ty in
      let state = S.fresh st in
      S.line st (Printf.sprintf "  %s = extractvalue { ptr } %s, 0" state token);
      let base =
        match List.rev path with
        | last :: _ -> (
            match String.split_on_char '$' last with b :: _ -> b | [] -> last)
        | [] -> ""
      in
      if base = "Sender" || base = "BytesSender" then
        S.line st
          (Printf.sprintf "  call void @__va_sync_sender_drop(ptr %s)" state)
      else if base = "Receiver" || base = "BytesReceiver" then
        S.line st
          (Printf.sprintf "  call void @__va_sync_receiver_drop(ptr %s)" state)
      else
        S.line st
          (Printf.sprintf "  call void @__va_sync_decref_free(ptr %s)" state)
  | Hir.Ty_named _ when Mir.is_package_ty "backdrop" "CancelSource" ty ->
      let node = extract 0 ty in
      S.line st (Printf.sprintf "  call void @__va_backdrop_close(ptr %s)" node)
  | Hir.Ty_named _ when Mir.is_package_ty "backdrop" "OwnedBackdrop" ty ->
      let node = extract 0 ty in
      S.line st
        (Printf.sprintf "  call void @__va_backdrop_release(ptr %s)" node)
  | Hir.Ty_join_handle _ ->
      let state = extract 0 ty in
      S.line st (Printf.sprintf "  call void @__va_detach_state(ptr %s)" state)
  | Hir.Ty_tuple elems ->
      List.iteri (fun i elem -> emit_drop st elem (extract i elem)) elems
  | Hir.Ty_record fields ->
      List.iteri
        (fun i (_, elem, _) -> emit_drop st elem (extract i elem))
        fields
  | Hir.Ty_array (Some n, elem) ->
      for i = 0 to n - 1 do
        emit_drop st elem (extract i elem)
      done
  | Hir.Ty_named path -> (
      match T.decl_of ctx path with
      | Some (Mir.Decl_struct (_, fields, _, _)) ->
          List.iteri
            (fun i (f : Hir.field) ->
              emit_drop st f.Hir.fty (extract i f.Hir.fty))
            fields
      | Some (Mir.Decl_alias (_, inner)) -> emit_drop st inner op
      | Some (Mir.Decl_enum (_, _, _, variants)) ->
          let payload_align =
            List.fold_left
              (fun acc (v : Hir.variant) ->
                max acc
                  (snd
                     (T.struct_size ctx
                        (List.map
                           (fun (f : Hir.field) -> f.Hir.fty)
                           v.Hir.vpayload))))
              4 variants
          in
          drop_tagged payload_align
            (List.mapi
               (fun idx (v : Hir.variant) ->
                 ( idx,
                   List.map (fun (f : Hir.field) -> f.Hir.fty) v.Hir.vpayload ))
               variants)
      | None -> ())
  | Hir.Ty_union members ->
      let payload_align =
        List.fold_left
          (fun acc member -> max acc (snd (T.size_align ctx member)))
          4 members
      in
      drop_tagged payload_align
        (List.mapi (fun idx member -> (idx, [ member ])) members)
  | Hir.Ty_range inner ->
      emit_drop st inner (extract 0 inner);
      emit_drop st inner (extract 1 inner)
  | Hir.Ty_optional inner when not (T.is_niche_optional ctx ty) ->
      let tag = extract 0 ty in
      let payload = extract 1 inner in
      let drop_label = S.fresh_label st "drop_some" in
      let done_label = S.fresh_label st "drop_done" in
      S.line st
        (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" tag drop_label
           done_label);
      S.line st (drop_label ^ ":");
      emit_drop st inner payload;
      S.line st (Printf.sprintf "  br label %%%s" done_label);
      S.line st (done_label ^ ":")
  | Hir.Ty_error_union (payload, _) ->
      let tag = extract 0 ty in
      let value = extract 1 payload in
      let is_ok = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq i32 %s, 0" is_ok tag);
      let drop_label = S.fresh_label st "drop_ok" in
      let done_label = S.fresh_label st "drop_done" in
      S.line st
        (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" is_ok drop_label
           done_label);
      S.line st (drop_label ^ ":");
      emit_drop st payload value;
      S.line st (Printf.sprintf "  br label %%%s" done_label);
      S.line st (done_label ^ ":")
  | _ -> ()

let intrinsic st result name ty_arg field args unwind =
  let ctx = st.S.env.ctx in
  let bits = T.ptr_bits ctx in
  (* Global error-union tag for the first variant of [path]. *)
  let error_tag path = T.error_tag_base ctx (Mir.decl_key path) + 1 in
  let result_error_tag r =
    match r.Mir.vty with
    | Hir.Ty_error_union (_, first :: _) -> error_tag first
    | _ -> 1
  in
  let status_tag st status tag =
    let is_err = S.fresh st in
    S.line st
      (Printf.sprintf "  %s = icmp ne i32 %s, 0" is_err (S.operand st status));
    let r = S.fresh st in
    S.line st (Printf.sprintf "  %s = select i1 %s, i32 %d, i32 0" r is_err tag);
    r
  in
  let bd_node st bd =
    let r = S.fresh st in
    S.line st
      (Printf.sprintf "  %s = extractvalue { ptr, ptr } %s, 0" r
         (S.operand st bd));
    r
  in
  match (name, args, result) with
  | ( ( "vec_load" | "vec_store" | "shuffle" | "select" | "reduce_add"
      | "reduce_mul" | "reduce_min" | "reduce_max" | "reduce_and" | "reduce_or"
      | "reduce_xor" ),
      _,
      _ ) ->
      Llvm_emit_ops_vec.intrinsic st result name ty_arg field args unwind
  | "splat", [ a ], Some r -> (
      match r.Mir.vty with
      | Hir.Ty_vec (lane, n) ->
          let ll = T.llvm_ty ctx r.Mir.vty in
          let scalar = V.convert st a (S.operand st a) lane in
          let ins = S.fresh st in
          S.line st
            (Printf.sprintf
               "  %s = insertelement %s zeroinitializer, %s %s, i32 0" ins ll
               (T.llvm_ty ctx lane) scalar);
          assign_typed st result
            (Printf.sprintf
               "shufflevector %s %s, %s zeroinitializer, <%d x i32> \
                zeroinitializer"
               ll ins ll n)
      | _ -> assign st result (S.operand st a))
  | "vec_extract", [ v; i ], Some _ ->
      let idx = V.convert st i (S.operand st i) (Hir.Ty_int Hir.I32) in
      assign_typed st result
        (Printf.sprintf "extractelement %s %s, i32 %s" (T.llvm_ty ctx v.Mir.vty)
           (S.operand st v) idx)
  | "vec_insert", [ v; i; x ], Some r ->
      let idx = V.convert st i (S.operand st i) (Hir.Ty_int Hir.I32) in
      let lane =
        match r.Mir.vty with Hir.Ty_vec (lane, _) -> lane | _ -> x.Mir.vty
      in
      let scalar = V.convert st x (S.operand st x) lane in
      assign_typed st result
        (Printf.sprintf "insertelement %s %s, %s %s, i32 %s"
           (T.llvm_ty ctx r.Mir.vty) (S.operand st v) (T.llvm_ty ctx lane)
           scalar idx)
  | "frozen_size", [ a ], Some _ ->
      let desc =
        match ty_arg with
        | Some t -> T.frozen_desc_name t
        | None -> T.frozen_desc_name a.Mir.vty
      in
      assign_typed st result
        (Printf.sprintf "call i64 @__va_frozen_size(ptr @%s, ptr %s)" desc
           (S.operand st a))
  | "frozen_copy", [ a; dst ], _ ->
      let desc =
        match ty_arg with
        | Some t -> T.frozen_desc_name t
        | None -> T.frozen_desc_name a.Mir.vty
      in
      S.line st
        (Printf.sprintf "  call void @__va_frozen_copy(ptr @%s, ptr %s, ptr %s)"
           desc (S.operand st a) (S.operand st dst))
  | "drop_value", [ a ], _ ->
      emit_drop st (Option.value ty_arg ~default:a.Mir.vty) (S.operand st a)
  | "zero_if_must_consume", [ a ], _ -> (
      (* Clear a vacated container slot, but only when the element
         carries an obligation: plain elements keep the documented
         stale-contents quarantine reading, while a stale handle
         slot must not resurrect a finished handle. *)
      match ty_arg with
      | Some ty
        when Mir.is_must_consume_ty_in ctx.T.decls ty
             || annotated_decl_of ctx ty <> None ->
          S.line st
            (Printf.sprintf "  store %s zeroinitializer, ptr %s"
               (T.llvm_ty ctx ty) (S.operand st a))
      | _ -> ())
  | "variant_of", a :: names, Some _ when names <> [] ->
      (* Args after the enum value are the variant name strings in
         tag order, plus a fallback last. Select by tag. *)
      let tag = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" tag
           (T.llvm_ty ctx a.Mir.vty) (S.operand st a));
      let str_ll = Printf.sprintf "{ ptr, i%d }" bits in
      let names = Array.of_list names in
      let selected = ref (S.operand st names.(Array.length names - 1)) in
      for i = Array.length names - 2 downto 0 do
        let cmp = S.fresh st in
        S.line st (Printf.sprintf "  %s = icmp eq i32 %s, %d" cmp tag i);
        let sel = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = select i1 %s, %s %s, %s %s" sel cmp str_ll
             (S.operand st names.(i))
             str_ll !selected);
        selected := sel
      done;
      assign st result !selected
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
  | ("sqrt" | "fabs" | "ceil" | "floor" | "trunc" | "rint"), [ a ], Some _ ->
      (* No fast-math flags: the intrinsic call is the operation, and
         surrounding arithmetic stays uncontracted. *)
      let ll = T.llvm_ty ctx a.Mir.vty in
      let intr =
        (match name with
          | "rint" -> "llvm.roundeven."
          | _ -> "llvm." ^ name ^ ".")
        ^ if ll = "double" then "f64" else "f32"
      in
      assign_typed st result
        (Printf.sprintf "call %s @%s(%s %s)" ll intr ll (S.operand st a))
  | "fma", [ a; b; c ], Some _ ->
      let ll = T.llvm_ty ctx a.Mir.vty in
      let suffix = if ll = "double" then "f64" else "f32" in
      assign_typed st result
        (Printf.sprintf "call %s @llvm.fma.%s(%s %s, %s %s, %s %s)" ll suffix ll
           (S.operand st a) ll (S.operand st b) ll (S.operand st c))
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
  | "const_cast", [ a ], Some r ->
      (* Constness is a type-level promise only: same pointer and
         length, no code. *)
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
  | ("fmt_lock" | "fmt_unlock"), [], Some _ ->
      S.line st (Printf.sprintf "  call void @__va_%s()" name);
      assign st result "0"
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
  | "fmt_buf_begin", [ state; buf ], Some _ ->
      let ll = T.llvm_ty ctx buf.Mir.vty in
      let ptr = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" ptr ll (S.operand st buf));
      let len = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 1" len ll (S.operand st buf));
      S.line st
        (Printf.sprintf
           "  call void @__va_fmt_buf_begin(ptr %s, ptr %s, i%d %s)"
           (S.operand st state) ptr bits len);
      assign st result "0"
  | "fmt_buf_begin_ptr", [ state; ptr; len ], Some _ ->
      S.line st
        (Printf.sprintf
           "  call void @__va_fmt_buf_begin(ptr %s, ptr %s, i%d %s)"
           (S.operand st state) (S.operand st ptr) bits (S.operand st len));
      assign st result "0"
  | "fmt_buf_begin_alloc", [ state; alloc ], Some _ ->
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_buf_begin_alloc(ptr %s, ptr %s)"
           (S.operand st state) (S.operand st alloc))
  | "fmt_buf_str", [ state; v ], Some _ ->
      let ll = T.llvm_ty ctx v.Mir.vty in
      let ptr = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" ptr ll (S.operand st v));
      let len = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 1" len ll (S.operand st v));
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_buf_str(ptr %s, ptr %s, i%d %s)"
           (S.operand st state) ptr bits len)
  | ("fmt_buf_i64" | "fmt_buf_u64"), state :: v :: spec, Some _ ->
      assign_typed st result
        (Printf.sprintf "call i32 @__va_%s(ptr %s, i64 %s, %s)" name
           (S.operand st state) (S.operand st v)
           (String.concat ", "
              (List.map (fun a -> "i32 " ^ S.operand st a) spec)))
  | "fmt_buf_f64", [ state; v; precision ], Some _ ->
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_buf_f64(ptr %s, double %s, i32 %s)"
           (S.operand st state) (S.operand st v) (S.operand st precision))
  | "fmt_buf_bool", [ state; v ], Some _ ->
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_buf_bool(ptr %s, i1 %s)"
           (S.operand st state) (S.operand st v))
  | "fmt_buf_char", [ state; v ], Some _ ->
      assign_typed st result
        (Printf.sprintf "call i32 @__va_fmt_buf_char(ptr %s, i32 %s)"
           (S.operand st state)
           (V.convert st v (S.operand st v) (Hir.Ty_int Hir.I32)))
  | "fmt_buf_result", [ state; status ], Some r ->
      let tag = status_tag st status (result_error_tag r) in
      assign_typed st result
        (Printf.sprintf "call %s @__va_fmt_buf_result(ptr %s, i32 %s)"
           (T.llvm_ty ctx r.Mir.vty) (S.operand st state) tag)
  | "fmt_frame_result", [ state; status ], Some r ->
      assign_typed st result
        (Printf.sprintf "call %s @__va_fmt_frame_result(ptr %s, i32 %s)"
           (T.llvm_ty ctx r.Mir.vty) (S.operand st state) (S.operand st status))
  | "fmt_alloc_result", [ state; status; alloc ], Some r ->
      (* Build collections.String | AllocError from buffer state:
         { tag, { { { ptr, cap }, len, cap, { true, alloc } } } }.
         On error the buffer is freed and tag is the status. *)
      let ll = T.llvm_ty ctx r.Mir.vty in
      let state_ll = Printf.sprintf "{ ptr, i%d, i%d, ptr, i32 }" bits bits in
      let load_field idx ty =
        let slot = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = getelementptr %s, ptr %s, i64 0, i32 %d" slot
             state_ll (S.operand st state) idx);
        let v = S.fresh st in
        S.line st (Printf.sprintf "  %s = load %s, ptr %s" v ty slot);
        v
      in
      let buf_ptr = load_field 0 "ptr" in
      let cap = load_field 1 (Printf.sprintf "i%d" bits) in
      let pos = load_field 2 (Printf.sprintf "i%d" bits) in
      let is_err = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = icmp ne i32 %s, 0" is_err (S.operand st status));
      let free_label = S.fresh_label st "fmt_alloc_err" in
      let done_label = S.fresh_label st "fmt_alloc_done" in
      S.line st
        (Printf.sprintf "  br i1 %s, label %%%s, label %%%s" is_err free_label
           done_label);
      S.line st (free_label ^ ":");
      S.line st
        (Printf.sprintf "  call void @__va_fmt_buf_free(ptr %s)"
           (S.operand st state));
      S.line st (Printf.sprintf "  br label %%%s" done_label);
      S.line st (done_label ^ ":");
      st.S.cur_label <- done_label;
      let step = ref "zeroinitializer" in
      let insert value_ty value indices =
        let next = S.fresh st in
        S.line st
          (Printf.sprintf "  %s = insertvalue %s %s, %s %s, %s" next ll !step
             value_ty value indices);
        step := next
      in
      insert "i32" (status_tag st status (result_error_tag r)) "0";
      insert "ptr" buf_ptr "1, 0, 0, 0";
      insert (Printf.sprintf "i%d" bits) cap "1, 0, 0, 1";
      insert (Printf.sprintf "i%d" bits) pos "1, 0, 1";
      insert (Printf.sprintf "i%d" bits) cap "1, 0, 2";
      insert "i1" "true" "1, 0, 3, 0";
      insert (T.llvm_ty ctx alloc.Mir.vty) (S.operand st alloc) "1, 0, 3, 1";
      assign st result !step
  | "host_write_bd", [ bd; fd; data ], Some r ->
      let node = bd_node st bd in
      let ptr = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 0" ptr
           (T.llvm_ty ctx data.Mir.vty)
           (S.operand st data));
      let len_w = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = extractvalue %s %s, 1" len_w
           (T.llvm_ty ctx data.Mir.vty)
           (S.operand st data));
      let len =
        if bits = 64 then len_w
        else
          let v = S.fresh st in
          S.line st (Printf.sprintf "  %s = sext i%d %s to i64" v bits len_w);
          v
      in
      let code = S.fresh st in
      S.line st
        (Printf.sprintf
           "  %s = call i64 @__va_host_write_bd(ptr %s, i64 %s, ptr %s, i64 %s)"
           code node (S.operand st fd) ptr len);
      let is_cancel = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq i64 %s, -10001" is_cancel code);
      let is_deadline = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = icmp eq i64 %s, -10002" is_deadline code);
      let is_err = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp slt i64 %s, 0" is_err code);
      let tag0 = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i32 %d, i32 0" tag0 is_err
           (error_tag [ "io"; "IoError" ]));
      let tag1 = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i32 %d, i32 %s" tag1 is_cancel
           (error_tag [ "backdrop"; "BackdropError" ])
           tag0);
      let tag = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i32 %d, i32 %s" tag is_deadline
           (error_tag [ "backdrop"; "BackdropError" ] + 1)
           tag1);
      let count64 = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i64 0, i64 %s" count64 is_err code);
      let count =
        if bits = 64 then count64
        else
          let v = S.fresh st in
          S.line st (Printf.sprintf "  %s = trunc i64 %s to i%d" v count64 bits);
          v
      in
      let ll = T.llvm_ty ctx r.Mir.vty in
      let step = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = insertvalue %s zeroinitializer, i32 %s, 0" step
           ll tag);
      assign_typed st result
        (Printf.sprintf "insertvalue %s %s, i%d %s, 1" ll step bits count)
  | "host_flush_bd", [ bd; fd ], Some r ->
      let node = bd_node st bd in
      let code = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = call i64 @__va_host_flush_bd(ptr %s, i64 %s)"
           code node (S.operand st fd));
      let is_cancel = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp eq i64 %s, -10001" is_cancel code);
      let is_deadline = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = icmp eq i64 %s, -10002" is_deadline code);
      let is_err = S.fresh st in
      S.line st (Printf.sprintf "  %s = icmp slt i64 %s, 0" is_err code);
      let tag0 = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i32 %d, i32 0" tag0 is_err
           (error_tag [ "io"; "IoError" ]));
      let tag1 = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i32 %d, i32 %s" tag1 is_cancel
           (error_tag [ "backdrop"; "BackdropError" ])
           tag0);
      let tag = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = select i1 %s, i32 %d, i32 %s" tag is_deadline
           (error_tag [ "backdrop"; "BackdropError" ] + 1)
           tag1);
      assign_typed st result
        (Printf.sprintf "insertvalue %s zeroinitializer, i32 %s, 0"
           (T.llvm_ty ctx r.Mir.vty) tag)
  | "fmt_fd_begin", [ state; ptr; len; fd ], Some _ ->
      S.line st
        (Printf.sprintf
           "  call void @__va_fmt_fd_begin(ptr %s, ptr %s, i%d %s, i32 %s)"
           (S.operand st state) (S.operand st ptr) bits (S.operand st len)
           (S.operand st fd));
      assign st result "0"
  | "fmt_fd_result", [ state; status ], Some r ->
      assign_typed st result
        (Printf.sprintf "call %s @__va_fmt_fd_result(ptr %s, i32 %s, i32 %d)"
           (T.llvm_ty ctx r.Mir.vty) (S.operand st state) (S.operand st status)
           (error_tag [ "io"; "IoError" ]))
  | "fmt_fd_result_bd", [ state; status; bd ], Some r ->
      assign_typed st result
        (Printf.sprintf
           "call %s @__va_fmt_fd_result_bd(ptr %s, i32 %s, ptr %s, i32 %d, i32 \
            %d, i32 %d)"
           (T.llvm_ty ctx r.Mir.vty) (S.operand st state) (S.operand st status)
           (bd_node st bd)
           (error_tag [ "io"; "IoError" ])
           (error_tag [ "backdrop"; "BackdropError" ])
           (error_tag [ "backdrop"; "BackdropError" ] + 1))
  | "fmt_writer_result", [ state; writer; status; bd ], Some r ->
      assign_typed st result
        (Printf.sprintf
           "call %s @__va_fmt_writer_result(ptr %s, ptr %s, i32 %s, ptr %s, \
            i32 %d, i32 %d, i32 %d)"
           (T.llvm_ty ctx r.Mir.vty) (S.operand st state) (S.operand st writer)
           (S.operand st status) (bd_node st bd)
           (error_tag [ "io"; "IoError" ])
           (error_tag [ "backdrop"; "BackdropError" ])
           (error_tag [ "backdrop"; "BackdropError" ] + 1))
  | "fmt_result", [ status ], Some r ->
      let ll = T.llvm_ty ctx r.Mir.vty in
      assign_typed st result
        (Printf.sprintf "insertvalue %s zeroinitializer, i32 %s, 0" ll
           (status_tag st status (result_error_tag r)))
  | "fmt_result_usize", [ status; len ], Some r ->
      let ll = T.llvm_ty ctx r.Mir.vty in
      let step = S.fresh st in
      S.line st
        (Printf.sprintf "  %s = insertvalue %s zeroinitializer, i32 %s, 0" step
           ll
           (status_tag st status (result_error_tag r)));
      assign_typed st result
        (Printf.sprintf "insertvalue %s %s, i%d %s, 1" ll step bits
           (S.operand st len))
  | _ -> (
      match result with
      | Some r -> assign st result (T.zero ctx r.Mir.vty)
      | None -> ())
