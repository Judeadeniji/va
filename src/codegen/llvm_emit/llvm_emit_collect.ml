open Va_hir
open Va_mir
module T = Llvm_emit_type
module Abi = Llvm_emit_abi
module V = Llvm_emit_value
module S = Llvm_emit_state

let panic_messages =
  [
    "integer overflow";
    "division by zero";
    "shift count out of range";
    "index out of bounds";
    "unwrap of null optional";
    "integer cast out of range";
    "float cast out of range";
    "explicit panic";
    "impossible branch reached";
  ]

let location_of source off =
  match source with
  | None -> None
  | Some (file, text) ->
      let off = min off (String.length text) in
      let line = ref 1 and col = ref 1 in
      for i = 0 to off - 1 do
        if text.[i] = '\n' then (
          incr line;
          col := 1)
        else incr col
      done;
      Some (Printf.sprintf "%s:%d:%d" file !line !col)

let collect_strings ?source (m : Mir.module_) =
  let acc = ref panic_messages in
  List.iter (fun (fn : Mir.fn) -> acc := fn.Mir.fname :: !acc) m.Mir.mfns;
  List.iter
    (fun (fn : Mir.fn) ->
      List.iter
        (fun (block : Mir.block) ->
          List.iter
            (fun (instr : Mir.instr) ->
              match instr.Mir.idesc with
              | Mir.Const
                  ( (( Hir.Lit_string | Hir.Lit_raw_string
                     | Hir.Lit_fenced_string ) as kind),
                    text ) ->
                  acc := V.unescape_string kind text :: !acc
              | _ when source <> None -> (
                  match
                    location_of source instr.Mir.ispan.Va_base.Span.start_off
                  with
                  | Some loc -> acc := loc :: !acc
                  | None -> ())
              | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Load _
              | Mir.Store _ | Mir.Load_ptr _ | Mir.Store_ptr _ | Mir.Addr_of _
              | Mir.Field_addr _ | Mir.Index_addr _ | Mir.Binary _ | Mir.Unary _
              | Mir.Call _ | Mir.Intrinsic _ | Mir.Convert _ | Mir.Aggregate _
              | Mir.Extract _ | Mir.Make_optional _ | Mir.Make_error_union _
              | Mir.Is_error _ | Mir.Unwrap_error _ | Mir.Unwrap_optional _
              | Mir.Is_null _ | Mir.Make_slice _ | Mir.Slice_len _
              | Mir.Bounds_check _ | Mir.Utf8_boundary_check _
              | Mir.Make_range _ | Mir.Closure _ | Mir.Asm _ | Mir.Global_ref _
              | Mir.Fn_ref _ | Mir.Fn_value _ | Mir.Discriminant _ | Mir.Defer_mark _ ->
                  ())
            block.Mir.binstrs)
        fn.Mir.fblocks)
    m.Mir.mfns;
  let sorted = List.sort_uniq String.compare !acc in
  List.mapi (fun i s -> (s, Printf.sprintf "__va_str_%d" i)) sorted

let esc s =
  let buf = Buffer.create (String.length s * 2) in
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string buf "\\22"
      | '\\' -> Buffer.add_string buf "\\5C"
      | '\n' -> Buffer.add_string buf "\\0A"
      | c when Char.code c >= 32 && Char.code c < 127 -> Buffer.add_char buf c
      | c -> Buffer.add_string buf (Printf.sprintf "\\%02X" (Char.code c)))
    s;
  Buffer.contents buf

let signature_decl ctx symbol (callee : Mir.value) =
  let params, ret, variadic =
    match callee.Mir.vty with
    | Hir.Ty_fn fn ->
        ( List.map (fun (_, t, _) -> t) fn.Hir.params,
          fn.Hir.ret,
          fn.Hir.variadic )
    | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
    | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_optional _
    | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
    | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_vec _ | Hir.Ty_tuple _
    | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_union _ | Hir.Ty_error_union _
    | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null
    | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
        ([], callee.Mir.vty, false)
  in
  Printf.sprintf "declare %s @%s(%s%s)\n"
    (Abi.internal_ret_ty ctx ret)
    symbol
    (Abi.internal_params_text ctx params ret)
    (if variadic then ", ..." else "")

(* Frozen deep-copy descriptors (decision 0088): one global per type
   reachable from a @frozen_size/@frozen_copy intrinsic. Layout:
   {kind, size, align, nfields, fields*} with fields {offset, desc,
   count}. Kinds: 0 scalar, 1 slice, 2 str, 3 aggregate, 4 array,
   5 optional, 6 union, 7 error union, 8 enum. *)
let frozen_descriptors ctx (m : Mir.module_) =
  let seen = ref [] in
  let out = ref [] in
  let align_up v a = if a <= 1 then v else (v + a - 1) / a * a in
  let rec gen ty =
    let name = T.frozen_desc_name ty in
    if List.mem name !seen then name
    else (
      seen := name :: !seen;
      let size, align = T.size_align ctx ty in
      let kind, fields =
        match ty with
        | Hir.Ty_slice (elem, _) -> (1, [ (0, gen elem, 0) ])
        | Hir.Ty_str -> (2, [ (0, gen (Hir.Ty_int Hir.U8), 0) ])
        | Hir.Ty_tuple elems ->
            let _, fields =
              List.fold_left
                (fun (off, acc) elem ->
                  let esize, ealign = T.size_align ctx elem in
                  let off = align_up off ealign in
                  (off + esize, acc @ [ (off, gen elem, 0) ]))
                (0, []) elems
            in
            (3, fields)
        | Hir.Ty_record rec_fields ->
            ( 3,
              List.map
                (fun (fname, fty, _) ->
                  ( Option.value (T.field_offset ctx ty fname) ~default:0,
                    gen fty,
                    0 ))
                rec_fields )
        | Hir.Ty_array (Some n, elem) -> (4, [ (0, gen elem, n) ])
        | Hir.Ty_optional inner ->
            if T.is_niche_optional ctx ty then (0, [])
            else
              let _, ialign = T.size_align ctx inner in
              (5, [ (align_up 1 ialign, gen inner, 0) ])
        | Hir.Ty_union members ->
            let a =
              List.fold_left
                (fun acc t -> max acc (snd (T.size_align ctx t)))
                4 members
            in
            (6, List.map (fun t -> (align_up 4 a, gen t, 0)) members)
        | Hir.Ty_error_union (payload, _) ->
            let _, palign = T.size_align ctx payload in
            let a = max 4 palign in
            (7, [ (align_up 4 a, gen payload, 0) ])
        | Hir.Ty_named path -> (
            match T.decl_of ctx path with
            | Some (Mir.Decl_struct (_, sfields, _, _)) ->
                ( 3,
                  List.map
                    (fun (f : Hir.field) ->
                      ( Option.value
                          (T.field_offset ctx ty f.Hir.fname)
                          ~default:0,
                        gen f.Hir.fty,
                        0 ))
                    sfields )
            | Some (Mir.Decl_enum (_, _, _, variants)) ->
                let a =
                  List.fold_left
                    (fun acc v ->
                      max acc
                        (snd
                           (T.struct_size ctx
                              (List.map (fun f -> f.Hir.fty) v.Hir.vpayload))))
                    4 variants
                in
                ( 8,
                  List.map
                    (fun v ->
                      let payload_ty =
                        Hir.Ty_tuple
                          (List.map (fun f -> f.Hir.fty) v.Hir.vpayload)
                      in
                      (align_up 4 a, gen payload_ty, 0))
                    variants )
            | Some (Mir.Decl_alias (_, inner)) -> (3, [ (0, gen inner, 0) ])
            | None -> (0, []))
        | _ -> (0, [])
      in
      let fields_text =
        if fields = [] then "null"
        else
          Printf.sprintf
            "getelementptr inbounds ([%d x { i64, ptr, i64 }], ptr @%s_fields, \
             i64 0, i64 0)"
            (List.length fields) name
      in
      if fields <> [] then
        out :=
          Printf.sprintf
            "@%s_fields = private constant [%d x { i64, ptr, i64 }] [%s]\n" name
            (List.length fields)
            (String.concat ", "
               (List.map
                  (fun (off, desc, count) ->
                    Printf.sprintf
                      "{ i64, ptr, i64 } { i64 %d, ptr @%s, i64 %d }" off desc
                      count)
                  fields))
          :: !out;
      out :=
        Printf.sprintf
          "@%s = private constant { i64, i64, i64, i64, ptr } { i64 %d, i64 \
           %d, i64 %d, i64 %d, ptr %s }\n"
          name kind size align (List.length fields) fields_text
        :: !out;
      name)
  in
  List.iter
    (fun (fn : Mir.fn) ->
      List.iter
        (fun (block : Mir.block) ->
          List.iter
            (fun (instr : Mir.instr) ->
              match instr.Mir.idesc with
              | Mir.Intrinsic (("frozen_size" | "frozen_copy"), Some ty, _, _)
                ->
                  ignore (gen ty)
              | _ -> ())
            block.Mir.binstrs)
        fn.Mir.fblocks)
    m.Mir.mfns;
  String.concat "" (List.rev !out)

let collect_declarations ctx (m : Mir.module_) local_names =
  let decls = ref [] in
  let add symbol text =
    if not (List.mem_assoc symbol !decls) then decls := (symbol, text) :: !decls
  in
  add "__va_frozen_descriptors" (frozen_descriptors ctx m);
  List.iter
    (fun (fn : Mir.fn) ->
      match fn.Mir.fextern with
      | Some _
        when (not fn.Mir.fhas_body)
             && not
                  (let last =
                     List.hd (List.rev (String.split_on_char '.' fn.Mir.fname))
                   in
                   String.starts_with ~prefix:"__va_host_" last
                   || String.starts_with ~prefix:"__va_backdrop_" last
                   || String.starts_with ~prefix:"__va_atomic_" last
                   || String.starts_with ~prefix:"__va_futex_" last
                   || last = "__va_now_ns"
                   || last = "__va_captured_errno_value"
                   || List.mem last
                        [
                          "memcpy";
                          "memmove";
                          "memset";
                          "memcmp";
                          "strlen";
                          "strcpy";
                          "strncpy";
                          "strcat";
                          "strcmp";
                          "memchr";
                        ]) ->
          (* __va_* symbols and the memory routines are declared or
             defined by the runtime in this module (weak definitions
             without libc, canonical declarations with it); a second
             declaration would redefine them. *)
          let param_tys =
            List.map (fun (p : Mir.value) -> p.Mir.vty) fn.Mir.fparams
          in
          let sret =
            match Abi.classify_ret ctx fn.Mir.fret with
            | Abi.Sret ->
                [ Printf.sprintf "ptr sret(%s)" (T.llvm_ty ctx fn.Mir.fret) ]
            | Abi.Direct _ | Abi.Indirect -> []
          in
          add fn.Mir.fname
            (Printf.sprintf "declare %s @%s(%s%s)\n"
               (Abi.ret_decl_text ctx fn.Mir.fret)
               fn.Mir.fname
               (String.concat ", " (sret @ Abi.param_decl_texts ctx param_tys))
               (if fn.Mir.fvariadic then ", ..." else ""))
      | Some _ | None -> ())
    m.Mir.mfns;
  List.iter
    (fun (fn : Mir.fn) ->
      List.iter
        (fun (block : Mir.block) ->
          List.iter
            (fun (instr : Mir.instr) ->
              match instr.Mir.idesc with
              | (Mir.Fn_ref path | Mir.Fn_value path) as desc -> (
                  let env : S.env =
                    {
                      S.ctx;
                      strings = [];
                      local_fns =
                        List.map
                          (fun (f : Mir.fn) -> (f.Mir.fname, f))
                          m.Mir.mfns;
                      can_panic = [];
                      frame_push = [];
                      flag_set_blocks = [];
                      flag_set_fns = [];
                      source = None;
                      pending_defs = Buffer.create 0;
                      tramp_counter = 0;
                      debug = false;
                      sanitize_access = false;
                      sanitize_thread = false;
                      dbg_next = 0;
                      dbg_metas = [];
                      prof_metas = [];
                      panic_weights = None;
                    }
                  in
                  match instr.Mir.iresult with
                  | Some callee when not (S.is_magic_fn path callee) -> (
                      let target = S.fn_target_symbol env path in
                      let joined =
                        let j = String.concat "." path in
                        if String.length j > 0 && j.[0] = '\x00' then
                          String.sub j 1 (String.length j - 1)
                        else j
                      in
                      if
                        (not (List.mem joined local_names))
                        && (not
                              (List.mem joined
                                 [ "panic"; "assert"; "debug_assert" ]))
                        && not
                             (String.starts_with ~prefix:"__va_host_" target
                             || String.starts_with ~prefix:"__va_backdrop_"
                                  target
                             || String.starts_with ~prefix:"__va_atomic_" target
                             || String.starts_with ~prefix:"__va_futex_" target
                             || target = "__va_now_ns"
                             || target = "__va_captured_errno_value")
                      then add target (signature_decl ctx target callee);
                      match desc with
                      | Mir.Fn_value _ ->
                          let thunk = S.fn_thunk_symbol env path callee in
                          let params, ret =
                            match callee.Mir.vty with
                            | Hir.Ty_fn fn ->
                                ( List.map (fun (_, ty, _) -> ty) fn.Hir.params,
                                  fn.Hir.ret )
                            | _ -> ([], callee.Mir.vty)
                          in
                          let large_ret = Abi.is_large_internal ctx ret in
                          (* The thunk receives the internal transport,
                             two-word pieces included. A target that is
                             only an extern declaration keeps the
                             aggregate descriptor, so repack for it. *)
                          let target_extern_decl =
                            List.exists
                              (fun (f : Mir.fn) ->
                                (f.Mir.fname = joined
                                || f.Mir.fname = String.concat "\x00" path)
                                && f.Mir.fextern <> None && not f.Mir.fhas_body)
                              m.Mir.mfns
                          in
                          let args =
                            List.concat_map
                              (fun (i, ty) ->
                                if Abi.is_large_internal ctx ty then
                                  [
                                    Printf.sprintf "ptr noalias readonly %%a%d"
                                      i;
                                  ]
                                else if Abi.is_two_word ty then
                                  [
                                    Printf.sprintf "ptr %%a%d.ptr" i;
                                    Printf.sprintf "i%d %%a%d.len"
                                      (T.ptr_bits ctx) i;
                                  ]
                                else
                                  [
                                    Printf.sprintf "%s %%a%d" (T.llvm_ty ctx ty)
                                      i;
                                  ])
                              (List.mapi (fun i ty -> (i, ty)) params)
                          in
                          let repack =
                            List.concat_map
                              (fun (i, ty) ->
                                if target_extern_decl && Abi.is_two_word ty then
                                  let ll = T.llvm_ty ctx ty in
                                  [
                                    Printf.sprintf
                                      "  %%a%d.piece = insertvalue %s \
                                       zeroinitializer, ptr %%a%d.ptr, 0\n"
                                      i ll i;
                                    Printf.sprintf
                                      "  %%a%d = insertvalue %s %%a%d.piece, \
                                       i%d %%a%d.len, 1\n"
                                      i ll i (T.ptr_bits ctx) i;
                                  ]
                                else [])
                              (List.mapi (fun i ty -> (i, ty)) params)
                          in
                          let call_args =
                            List.concat_map
                              (fun (i, ty) ->
                                if Abi.is_large_internal ctx ty then
                                  [
                                    Printf.sprintf "ptr noalias readonly %%a%d"
                                      i;
                                  ]
                                else if
                                  Abi.is_two_word ty && not target_extern_decl
                                then
                                  [
                                    Printf.sprintf "ptr %%a%d.ptr" i;
                                    Printf.sprintf "i%d %%a%d.len"
                                      (T.ptr_bits ctx) i;
                                  ]
                                else
                                  [
                                    Printf.sprintf "%s %%a%d" (T.llvm_ty ctx ty)
                                      i;
                                  ])
                              (List.mapi (fun i ty -> (i, ty)) params)
                          in
                          let ret_ll = Abi.internal_ret_ty ctx ret in
                          let sret_arg =
                            if large_ret then
                              [
                                Printf.sprintf "ptr noalias sret(%s) %%sret"
                                  (T.llvm_ty ctx ret);
                              ]
                            else []
                          in
                          let body =
                            String.concat "" repack
                            ^
                            if large_ret then
                              Printf.sprintf "  call void @%s(%s)\n  ret void\n"
                                target
                                (String.concat ", " (sret_arg @ call_args))
                            else if T.is_void ret then
                              Printf.sprintf "  call void @%s(%s)\n  ret void\n"
                                target
                                (String.concat ", " call_args)
                            else
                              Printf.sprintf
                                "  %%r = call %s @%s(%s)\n  ret %s %%r\n" ret_ll
                                target
                                (String.concat ", " call_args)
                                ret_ll
                          in
                          add thunk
                            (Printf.sprintf
                               "define internal %s @%s(%s) {\n\
                               \                                entry:\n\
                                %s}\n"
                               ret_ll thunk
                               (String.concat ", "
                                  (sret_arg @ ("ptr %env" :: args)))
                               body)
                      | Mir.Fn_ref _ -> ()
                      | _ -> ())
                  | Some _ | None -> ())
              | Mir.Binary (op, a, _, _)
                when T.int_bits ctx a.Mir.vty <> None
                     ||
                     match a.Mir.vty with
                     | Hir.Ty_vec (Hir.Ty_int _, _) -> true
                     | _ -> false -> (
                  let ll = T.llvm_ty ctx a.Mir.vty in
                  let mask_ll =
                    match a.Mir.vty with
                    | Hir.Ty_vec (_, n) -> Printf.sprintf "<%d x i1>" n
                    | _ -> "i1"
                  in
                  (match a.Mir.vty with
                  | Hir.Ty_vec (_, n) ->
                      let intr =
                        Printf.sprintf "llvm.vector.reduce.or.v%di1" n
                      in
                      add intr
                        (Printf.sprintf "declare i1 @%s(<%d x i1>)\n" intr n)
                  | _ -> ());
                  let prefix = if T.is_signed_int a.Mir.vty then "s" else "u" in
                  match op with
                  | Va_syntax.Ast.Add | Va_syntax.Ast.Sub | Va_syntax.Ast.Mul
                  | Va_syntax.Ast.Mul_sat ->
                      let name =
                        match op with
                        | Va_syntax.Ast.Add -> "add"
                        | Va_syntax.Ast.Sub -> "sub"
                        | _ -> "mul"
                      in
                      let intr =
                        Printf.sprintf "llvm.%s%s.with.overflow.%s" prefix name
                          (T.mangled ctx a.Mir.vty)
                      in
                      add intr
                        (Printf.sprintf "declare { %s, %s } @%s(%s, %s)\n" ll
                           mask_ll intr ll ll)
                  | Va_syntax.Ast.Add_sat | Va_syntax.Ast.Sub_sat ->
                      let name =
                        match op with
                        | Va_syntax.Ast.Add_sat -> "add"
                        | _ -> "sub"
                      in
                      let intr =
                        Printf.sprintf "llvm.%s%s.sat.%s" prefix name
                          (T.mangled ctx a.Mir.vty)
                      in
                      add intr
                        (Printf.sprintf "declare %s @%s(%s, %s)\n" ll intr ll ll)
                  | Va_syntax.Ast.Div | Va_syntax.Ast.Rem
                  | Va_syntax.Ast.Add_wrap | Va_syntax.Ast.Sub_wrap
                  | Va_syntax.Ast.Mul_wrap | Va_syntax.Ast.Shl
                  | Va_syntax.Ast.Shr | Va_syntax.Ast.Bit_and
                  | Va_syntax.Ast.Bit_xor | Va_syntax.Ast.Bit_or
                  | Va_syntax.Ast.Eq | Va_syntax.Ast.Not_eq | Va_syntax.Ast.Lt
                  | Va_syntax.Ast.Le | Va_syntax.Ast.Gt | Va_syntax.Ast.Ge
                  | Va_syntax.Ast.And | Va_syntax.Ast.Or | Va_syntax.Ast.Is_type
                    ->
                      ())
              | Mir.Intrinsic (name, _, _, args) -> (
                  match args with
                  | a :: _ -> (
                      let ll = T.llvm_ty ctx a.Mir.vty in
                      match name with
                      | "byte_swap" ->
                          let intr = "llvm.bswap." ^ ll in
                          add intr
                            (Printf.sprintf "declare %s @%s(%s)\n" ll intr ll)
                      | "clz" ->
                          let intr = "llvm.ctlz." ^ ll in
                          add intr
                            (Printf.sprintf "declare %s @%s(%s, i1)\n" ll intr
                               ll)
                      | "ctz" ->
                          let intr = "llvm.cttz." ^ ll in
                          add intr
                            (Printf.sprintf "declare %s @%s(%s, i1)\n" ll intr
                               ll)
                      | "pop_count" ->
                          let intr = "llvm.ctpop." ^ ll in
                          add intr
                            (Printf.sprintf "declare %s @%s(%s)\n" ll intr ll)
                      | "sqrt" | "fabs" | "ceil" | "floor" | "trunc" | "rint" ->
                          (* Float hardware intrinsics (decision 0098).
                             Availability was checked against the
                             declared target, so these always select
                             an instruction, never a libm call. *)
                          let base =
                            match name with
                            | "rint" -> "llvm.roundeven."
                            | _ -> "llvm." ^ name ^ "."
                          in
                          let suffix = if ll = "double" then "f64" else "f32" in
                          let intr = base ^ suffix in
                          add intr
                            (Printf.sprintf "declare %s @%s(%s)\n" ll intr ll)
                      | "fma" ->
                          let suffix = if ll = "double" then "f64" else "f32" in
                          let intr = "llvm.fma." ^ suffix in
                          add intr
                            (Printf.sprintf "declare %s @%s(%s, %s, %s)\n" ll
                               intr ll ll ll)
                      | "reduce_add" | "reduce_mul" -> (
                          match a.Mir.vty with
                          | Hir.Ty_vec ((Hir.Ty_int _ as lane), _) ->
                              let lane_ll = T.llvm_ty ctx lane in
                              let intr =
                                Printf.sprintf "llvm.%s%s.with.overflow.%s"
                                  (if T.is_signed_int lane then "s" else "u")
                                  (if name = "reduce_add" then "add" else "mul")
                                  lane_ll
                              in
                              add intr
                                (Printf.sprintf
                                   "declare { %s, i1 } @%s(%s, %s)\n" lane_ll
                                   intr lane_ll lane_ll)
                          | _ -> ())
                      | "reduce_min" | "reduce_max" -> (
                          match a.Mir.vty with
                          | Hir.Ty_vec ((Hir.Ty_float _ as lane), _) ->
                              let lane_ll = T.llvm_ty ctx lane in
                              let intr =
                                (if name = "reduce_min" then "llvm.minimum."
                                 else "llvm.maximum.")
                                ^ lane_ll
                              in
                              add intr
                                (Printf.sprintf "declare %s @%s(%s, %s)\n"
                                   lane_ll intr lane_ll lane_ll)
                          | _ -> ())
                      | _ -> ())
                  | [] -> ())
              | Mir.Binary _ | Mir.Const _ | Mir.Null | Mir.Zero _
              | Mir.Alloca _ | Mir.Load _ | Mir.Store _ | Mir.Load_ptr _
              | Mir.Store_ptr _ | Mir.Addr_of _ | Mir.Field_addr _
              | Mir.Index_addr _ | Mir.Unary _ | Mir.Call _ | Mir.Convert _
              | Mir.Aggregate _ | Mir.Extract _ | Mir.Make_optional _
              | Mir.Make_error_union _ | Mir.Is_error _ | Mir.Unwrap_error _
              | Mir.Unwrap_optional _ | Mir.Is_null _ | Mir.Make_slice _
              | Mir.Slice_len _ | Mir.Bounds_check _ | Mir.Utf8_boundary_check _
              | Mir.Make_range _ | Mir.Closure _ | Mir.Asm _ | Mir.Global_ref _
              | Mir.Discriminant _ | Mir.Defer_mark _ ->
                  ())
            block.Mir.binstrs)
        fn.Mir.fblocks)
    m.Mir.mfns;
  List.rev_map snd !decls
