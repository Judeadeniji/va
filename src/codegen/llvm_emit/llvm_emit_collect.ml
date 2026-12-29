open Va_hir
open Va_mir
module T = Llvm_emit_type
module Abi = Llvm_emit_abi
module V = Llvm_emit_value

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
              | Mir.Bounds_check _ | Mir.Make_range _ | Mir.Closure _
              | Mir.Asm _ | Mir.Global_ref _ | Mir.Fn_ref _ | Mir.Discriminant _
                ->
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
    | Hir.Ty_slice _ | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _
    | Hir.Ty_record _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error
    | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
    | Hir.Ty_type | Hir.Ty_invalid ->
        ([], callee.Mir.vty, false)
  in
  Printf.sprintf "declare %s @%s(%s%s)\n" (T.llvm_ty ctx ret) symbol
    (String.concat ", " (List.map (T.llvm_ty ctx) params))
    (if variadic then ", ..." else "")

let collect_declarations ctx (m : Mir.module_) local_names =
  let decls = ref [] in
  let add symbol text =
    if not (List.mem_assoc symbol !decls) then decls := (symbol, text) :: !decls
  in
  List.iter
    (fun (fn : Mir.fn) ->
      match fn.Mir.fextern with
      | Some _ when not fn.Mir.fhas_body ->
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
              | Mir.Fn_ref path -> (
                  match (path, instr.Mir.iresult) with
                  | [ name ], _ when List.mem name local_names -> ()
                  | [ name ], Some callee
                    when not
                           (List.mem name
                              [
                                "join";
                                "detach";
                                "child";
                                "is_done";
                                "check";
                                "cancel";
                                "close";
                                "with_deadline";
                                "with_timeout";
                              ]) ->
                      let symbol = "va.method." ^ T.sanitize name in
                      add symbol (signature_decl ctx symbol callee)
                  | _, Some callee ->
                      let joined = String.concat "." path in
                      if
                        List.mem joined local_names
                        || List.mem joined
                             [
                               "thread.spawn";
                               "thread.scope";
                               "backdrop.root";
                               "backdrop.with_cancel";
                               "os.errno";
                               "panic";
                               "assert";
                               "debug_assert";
                             ]
                      then ()
                      else
                        let symbol = "va.ext." ^ T.sanitize joined in
                        add symbol (signature_decl ctx symbol callee)
                  | _, None -> ())
              | Mir.Binary (op, a, _, _) when T.int_bits ctx a.Mir.vty <> None
                -> (
                  let ll = T.llvm_ty ctx a.Mir.vty in
                  let prefix = if T.is_signed_int a.Mir.vty then "s" else "u" in
                  match op with
                  | Va_syntax.Ast.Add | Va_syntax.Ast.Sub | Va_syntax.Ast.Mul ->
                      let name =
                        match op with
                        | Va_syntax.Ast.Add -> "add"
                        | Va_syntax.Ast.Sub -> "sub"
                        | _ -> "mul"
                      in
                      let intr =
                        Printf.sprintf "llvm.%s%s.with.overflow.%s" prefix name
                          ll
                      in
                      add intr
                        (Printf.sprintf "declare { %s, i1 } @%s(%s, %s)\n" ll
                           intr ll ll)
                  | Va_syntax.Ast.Add_sat | Va_syntax.Ast.Sub_sat
                  | Va_syntax.Ast.Mul_sat ->
                      let name =
                        match op with
                        | Va_syntax.Ast.Add_sat -> "add"
                        | Va_syntax.Ast.Sub_sat -> "sub"
                        | _ -> "mul"
                      in
                      let intr =
                        Printf.sprintf "llvm.%s%s.sat.%s" prefix name ll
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
                      | _ -> ())
                  | [] -> ())
              | Mir.Binary _ | Mir.Const _ | Mir.Null | Mir.Zero _
              | Mir.Alloca _ | Mir.Load _ | Mir.Store _ | Mir.Load_ptr _
              | Mir.Store_ptr _ | Mir.Addr_of _ | Mir.Field_addr _
              | Mir.Index_addr _ | Mir.Unary _ | Mir.Call _ | Mir.Convert _
              | Mir.Aggregate _ | Mir.Extract _ | Mir.Make_optional _
              | Mir.Make_error_union _ | Mir.Is_error _ | Mir.Unwrap_error _
              | Mir.Unwrap_optional _ | Mir.Is_null _ | Mir.Make_slice _
              | Mir.Slice_len _ | Mir.Bounds_check _ | Mir.Make_range _
              | Mir.Closure _ | Mir.Asm _ | Mir.Global_ref _
              | Mir.Discriminant _ ->
                  ())
            block.Mir.binstrs)
        fn.Mir.fblocks)
    m.Mir.mfns;
  List.rev_map snd !decls
