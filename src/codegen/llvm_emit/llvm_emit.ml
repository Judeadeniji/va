open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value
module Abi = Llvm_emit_abi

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
                  | [ name ], Some callee ->
                      let symbol = "va.method." ^ T.sanitize name in
                      add symbol (signature_decl ctx symbol callee)
                  | _, Some callee ->
                      let joined = String.concat "." path in
                      if List.mem joined local_names then ()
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
                  | Va_syntax.Ast.And | Va_syntax.Ast.Or ->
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

let main_wrapper ctx (m : Mir.module_) =
  match
    List.find_opt (fun (fn : Mir.fn) -> fn.Mir.fname = "main") m.Mir.mfns
  with
  | None -> ""
  | Some main ->
      let buf = Buffer.create 1024 in
      Buffer.add_string buf
        "define i32 @__va_main_entry() {\n\
         entry:\n\
        \  call void @__va_install_stack_guard()\n";
      List.iteri
        (fun i (fn : Mir.fn) ->
          if
            String.length fn.Mir.fname > 5
            && String.sub fn.Mir.fname 0 5 = "init."
          then (
            let global_name =
              String.sub fn.Mir.fname 5 (String.length fn.Mir.fname - 5)
            in
            Buffer.add_string buf
              (Printf.sprintf "  %%init.val%d = call %s @%s()\n" i
                 (T.llvm_ty ctx fn.Mir.fret)
                 (T.fn_symbol fn.Mir.fname));
            Buffer.add_string buf
              (Printf.sprintf "  store %s %%init.val%d, ptr @va.global.%s\n"
                 (T.llvm_ty ctx fn.Mir.fret)
                 i (T.sanitize global_name));
            Buffer.add_string buf
              (Printf.sprintf
                 "  %%flag.init%d = load i32, ptr @__va_panic_flag\n" i);
            Buffer.add_string buf
              (Printf.sprintf "  %%bad.init%d = icmp ne i32 %%flag.init%d, 0\n"
                 i i);
            Buffer.add_string buf
              (Printf.sprintf
                 "  br i1 %%bad.init%d, label %%panic.init%d, label %%ok.init%d\n"
                 i i i);
            Buffer.add_string buf (Printf.sprintf "panic.init%d:\n" i);
            Buffer.add_string buf "  call void @__va_panic_print_exit()\n";
            Buffer.add_string buf "  ret i32 101\n";
            Buffer.add_string buf (Printf.sprintf "ok.init%d:\n" i)))
        m.Mir.mfns;
      (match main.Mir.fret with
      | Hir.Ty_void | Hir.Ty_never ->
          Buffer.add_string buf "  call void @main()\n  ret i32 0\n"
      | Hir.Ty_error_union _ ->
          Buffer.add_string buf
            (Printf.sprintf
               "  %%result = call %s @main()\n\
               \  %%tag = extractvalue %s %%result, 0\n\
               \  %%is.err = icmp ne i32 %%tag, 0\n\
               \  %%code = select i1 %%is.err, i32 1, i32 0\n\
               \  ret i32 %%code\n"
               (T.llvm_ty ctx main.Mir.fret)
               (T.llvm_ty ctx main.Mir.fret))
      | Hir.Ty_int _ ->
          Buffer.add_string buf
            (Printf.sprintf "  %%result = call %s @main()\n"
               (T.llvm_ty ctx main.Mir.fret));
          if T.llvm_ty ctx main.Mir.fret = "i32" then
            Buffer.add_string buf "  ret i32 %result\n"
          else
            Buffer.add_string buf
              (Printf.sprintf
                 "  %%code = trunc %s %%result to i32\n  ret i32 %%code\n"
                 (T.llvm_ty ctx main.Mir.fret))
      | Hir.Ty_bool | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _
      | Hir.Ty_optional _ | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
      | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _ | Hir.Ty_array _
      | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _ | Hir.Ty_fn _
      | Hir.Ty_union _ | Hir.Ty_error | Hir.Ty_join_handle _ | Hir.Ty_literal _
      | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
          Buffer.add_string buf
            (Printf.sprintf "  call %s @main()\n  ret i32 0\n"
               (T.llvm_ty ctx main.Mir.fret)));
      Buffer.add_string buf "}\n";
      Buffer.contents buf

let extern_thunks ctx (m : Mir.module_) =
  List.filter_map
    (fun (fn : Mir.fn) ->
      match fn.Mir.fextern with
      | Some _ when fn.Mir.fhas_body && fn.Mir.fname <> "main" ->
          let counter = ref 0 in
          let fresh () =
            incr counter;
            Printf.sprintf "%%t%d" !counter
          in
          let pre = Buffer.create 512 in
          let line s = Buffer.add_string pre (s ^ "\n") in
          let param_tys =
            List.map (fun (p : Mir.value) -> p.Mir.vty) fn.Mir.fparams
          in
          let sret = Abi.classify_ret ctx fn.Mir.fret = Abi.Sret in
          (* ABI parameters with names; reconstruct VA values. *)
          let abi_params = ref [] in
          if sret then
            abi_params :=
              [
                Printf.sprintf "ptr sret(%s) %%sret" (T.llvm_ty ctx fn.Mir.fret);
              ];
          let va_args =
            List.mapi
              (fun i ty ->
                match Abi.classify_arg ctx ty with
                | Abi.Direct lls when Abi.is_aggregate ctx ty ->
                    let names =
                      List.map
                        (fun ll ->
                          let n =
                            Printf.sprintf "%%a%d_%s" i
                              ( fresh () |> fun x ->
                                String.sub x 2 (String.length x - 2) )
                          in
                          abi_params :=
                            !abi_params @ [ Printf.sprintf "%s %s" ll n ];
                          (ll, n))
                        lls
                    in
                    let slot = fresh () in
                    line
                      (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx ty));
                    List.iteri
                      (fun j (ll, n) ->
                        let p =
                          if j = 0 then slot
                          else
                            let r = fresh () in
                            line
                              (Printf.sprintf
                                 "  %s = getelementptr i8, ptr %s, i64 %d" r
                                 slot (j * 8));
                            r
                        in
                        line (Printf.sprintf "  store %s %s, ptr %s" ll n p))
                      names;
                    let v = fresh () in
                    line
                      (Printf.sprintf "  %s = load %s, ptr %s" v
                         (T.llvm_ty ctx ty) slot);
                    Printf.sprintf "%s %s" (T.llvm_ty ctx ty) v
                | Abi.Direct [ ll ] ->
                    let n = Printf.sprintf "%%a%d" i in
                    abi_params :=
                      !abi_params
                      @ [ Printf.sprintf "%s%s %s" ll (Abi.ext_attr ty) n ];
                    let v =
                      match ty with
                      | Hir.Ty_bool ->
                          let r = fresh () in
                          line (Printf.sprintf "  %s = icmp ne i8 %s, 0" r n);
                          r
                      | _ -> n
                    in
                    Printf.sprintf "%s %s" (T.llvm_ty ctx ty) v
                | Abi.Direct lls ->
                    let n = Printf.sprintf "%%a%d" i in
                    List.iter
                      (fun ll ->
                        abi_params :=
                          !abi_params @ [ Printf.sprintf "%s %s" ll n ])
                      lls;
                    Printf.sprintf "%s %s" (T.llvm_ty ctx ty) n
                | Abi.Indirect ->
                    let n = Printf.sprintf "%%a%d" i in
                    abi_params :=
                      !abi_params
                      @ [ Printf.sprintf "ptr%s %s" (Abi.byval_attr ctx ty) n ];
                    let v = fresh () in
                    line
                      (Printf.sprintf "  %s = load %s, ptr %s" v
                         (T.llvm_ty ctx ty) n);
                    Printf.sprintf "%s %s" (T.llvm_ty ctx ty) v
                | Abi.Sret ->
                    let n = Printf.sprintf "%%a%d" i in
                    abi_params := !abi_params @ [ Printf.sprintf "ptr %s" n ];
                    Printf.sprintf "%s %s" (T.llvm_ty ctx ty) n)
              param_tys
          in
          let args = String.concat ", " va_args in
          let ret_ll = T.llvm_ty ctx fn.Mir.fret in
          let post = Buffer.create 512 in
          let pline s = Buffer.add_string post (s ^ "\n") in
          let call, ret, panic_ret =
            match fn.Mir.fret with
            | Hir.Ty_void | Hir.Ty_never ->
                ( Printf.sprintf "  call void @va.impl.%s(%s)\n"
                    (T.sanitize fn.Mir.fname) args,
                  "  ret void\n",
                  "  ret void\n" )
            | _ when sret ->
                pline (Printf.sprintf "  store %s %%result, ptr %%sret" ret_ll);
                ( Printf.sprintf "  %%result = call %s @va.impl.%s(%s)\n" ret_ll
                    (T.sanitize fn.Mir.fname) args,
                  Buffer.contents post ^ "  ret void\n",
                  "  ret void\n" )
            | _ -> (
                match Abi.classify_ret ctx fn.Mir.fret with
                | Abi.Direct lls when Abi.is_aggregate ctx fn.Mir.fret ->
                    let slot = fresh () in
                    pline (Printf.sprintf "  %s = alloca %s" slot ret_ll);
                    pline
                      (Printf.sprintf "  store %s %%result, ptr %s" ret_ll slot);
                    let pieces =
                      List.mapi
                        (fun j ll ->
                          let p =
                            if j = 0 then slot
                            else
                              let r = fresh () in
                              pline
                                (Printf.sprintf
                                   "  %s = getelementptr i8, ptr %s, i64 %d" r
                                   slot (j * 8));
                              r
                          in
                          let v = fresh () in
                          pline (Printf.sprintf "  %s = load %s, ptr %s" v ll p);
                          (ll, v))
                        lls
                    in
                    let ret_val =
                      match pieces with
                      | [ (ll, v) ] -> Printf.sprintf "  ret %s %s\n" ll v
                      | _ ->
                          let agg_ty =
                            "{ "
                            ^ String.concat ", " (List.map fst pieces)
                            ^ " }"
                          in
                          let cur = ref "zeroinitializer" in
                          List.iteri
                            (fun j (ll, v) ->
                              let r = fresh () in
                              pline
                                (Printf.sprintf
                                   "  %s = insertvalue %s %s, %s %s, %d" r
                                   agg_ty !cur ll v j);
                              cur := r)
                            pieces;
                          Printf.sprintf "  ret %s %s\n" agg_ty !cur
                    in
                    ( Printf.sprintf "  %%result = call %s @va.impl.%s(%s)\n"
                        ret_ll (T.sanitize fn.Mir.fname) args,
                      Buffer.contents post ^ ret_val,
                      Printf.sprintf "  ret %s zeroinitializer\n"
                        (Abi.ret_decl_text ctx fn.Mir.fret) )
                | Abi.Direct _ | Abi.Indirect | Abi.Sret ->
                    let ret_val =
                      match fn.Mir.fret with
                      | Hir.Ty_bool ->
                          let r = fresh () in
                          pline
                            (Printf.sprintf "  %s = zext i1 %%result to i8" r);
                          Printf.sprintf "  ret i8 %s\n" r
                      | _ ->
                          Printf.sprintf "  ret %s %%result\n"
                            (Abi.scalar_ll ctx fn.Mir.fret)
                    in
                    ( Printf.sprintf "  %%result = call %s @va.impl.%s(%s)\n"
                        ret_ll (T.sanitize fn.Mir.fname) args,
                      Buffer.contents post ^ ret_val,
                      Printf.sprintf "  ret %s 0\n"
                        (Abi.scalar_ll ctx fn.Mir.fret) ))
          in
          Some
            (Printf.sprintf
               "define %s @%s(%s) {\n\
                entry:\n\
               \  store i32 0, ptr @__va_panic_flag\n\
                %s%s  %%flag = load i32, ptr @__va_panic_flag\n\
               \  %%bad = icmp ne i32 %%flag, 0\n\
               \  br i1 %%bad, label %%panic, label %%ok\n\
                panic:\n\
               \  call void @__va_panic_print_exit()\n\
                %sok:\n\
                %s}\n"
               (Abi.ret_decl_text ctx fn.Mir.fret)
               fn.Mir.fname
               (String.concat ", " !abi_params)
               (Buffer.contents pre) call panic_ret ret)
      | Some _ | None -> None)
    m.Mir.mfns

let emit_module ?source ?(debug_info = false) ~target (m : Mir.module_) =
  let ctx = T.make ~target m in
  let strings = collect_strings ?source m in
  let local_names = List.map (fun (fn : Mir.fn) -> fn.Mir.fname) m.Mir.mfns in
  let env : S.env =
    {
      ctx;
      strings;
      local_fns = List.map (fun (fn : Mir.fn) -> (fn.Mir.fname, fn)) m.Mir.mfns;
      source;
      pending_defs = Buffer.create 4096;
      tramp_counter = 0;
      debug = debug_info;
      dbg_next = 10;
      dbg_metas = [];
    }
  in
  let buf = Buffer.create 16384 in
  Buffer.add_string buf "; VA module (Phase 4 LLVM lowering, D-CMP-3)\n";
  Buffer.add_string buf
    (Printf.sprintf "target datalayout = \"%s\"\n" (T.datalayout target));
  Buffer.add_string buf
    (Printf.sprintf "target triple = \"%s\"\n\n" (Va_base.Target.triple target));
  List.iter
    (fun (content, name) ->
      Buffer.add_string buf
        (Printf.sprintf
           "@%s = private unnamed_addr constant [%d x i8] c\"%s\\00\"\n" name
           (String.length content + 1)
           (esc content)))
    strings;
  List.iter
    (fun (g : Mir.global) ->
      Buffer.add_string buf
        (Printf.sprintf "@va.global.%s = internal global %s %s\n"
           (T.sanitize g.Mir.gname) (T.llvm_ty ctx g.Mir.gty)
           (T.zero ctx g.Mir.gty)))
    m.Mir.mglobals;
  Buffer.add_char buf '\n';
  Buffer.add_string buf (Llvm_emit_runtime.emit target);
  List.iter (Buffer.add_string buf) (collect_declarations ctx m local_names);
  Buffer.add_char buf '\n';
  List.iter
    (fun (fn : Mir.fn) ->
      match fn.Mir.fextern with
      | Some _ when not fn.Mir.fhas_body -> ()
      | Some _ | None ->
          Buffer.add_string buf (Llvm_emit_fn.emit_fn env fn);
          Buffer.add_char buf '\n')
    m.Mir.mfns;
  Buffer.add_buffer buf env.S.pending_defs;
  List.iter (Buffer.add_string buf) (extern_thunks ctx m);
  let wrapper = main_wrapper ctx m in
  if wrapper <> "" then (
    Buffer.add_string buf wrapper;
    Buffer.add_char buf '\n';
    Buffer.add_string buf (Llvm_emit_start.emit target));
  if debug_info then (
    let file = match source with Some (file, _) -> file | None -> "<input>" in
    let esc_file =
      String.concat "\\22"
        (String.split_on_char '"'
           (String.concat "\\\\" (String.split_on_char '\\' file)))
    in
    Buffer.add_string buf
      "declare void @llvm.dbg.declare(metadata, metadata, metadata)\n";
    Buffer.add_string buf "!llvm.dbg.cu = !{!0}\n";
    Buffer.add_string buf "!llvm.module.flags = !{!1, !2}\n";
    Buffer.add_string buf
      "!0 = distinct !DICompileUnit(language: DW_LANG_C99, file: !3, producer: \
       \"va 0.1.0\", isOptimized: false, runtimeVersion: 0, emissionKind: \
       FullDebug, enums: !6, retainedTypes: !6, globals: !6, imports: !6)\n";
    Buffer.add_string buf "!1 = !{i32 2, !\"Dwarf Version\", i32 5}\n";
    Buffer.add_string buf "!2 = !{i32 2, !\"Debug Info Version\", i32 3}\n";
    Buffer.add_string buf
      (Printf.sprintf "!3 = !DIFile(filename: \"%s\", directory: \".\")\n"
         esc_file);
    Buffer.add_string buf
      "!4 = !DIBasicType(name: \"i64\", size: 64, encoding: DW_ATE_signed)\n";
    Buffer.add_string buf "!5 = !DISubroutineType(types: !6)\n";
    Buffer.add_string buf "!6 = !{}\n";
    List.iter
      (fun (id, text) ->
        Buffer.add_string buf (Printf.sprintf "!%d = %s\n" id text))
      (List.rev env.S.dbg_metas));
  Buffer.contents buf
