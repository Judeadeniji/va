open Va_hir
open Va_mir
module T = Llvm_emit_type
module S = Llvm_emit_state
module V = Llvm_emit_value
module Abi = Llvm_emit_abi

let main_wrapper (env : S.env) (m : Mir.module_) =
  let ctx = env.S.ctx in
  match
    List.find_opt (fun (fn : Mir.fn) -> fn.Mir.fname = "main") m.Mir.mfns
  with
  | None -> ""
  | Some main ->
      let buf = Buffer.create 1024 in
      let main_symbol = T.fn_symbol_ctx ctx "main" in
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
            if Abi.is_large_internal ctx fn.Mir.fret then (
              Buffer.add_string buf
                (Printf.sprintf "  %%init.slot%d = alloca %s\n" i
                   (T.llvm_ty ctx fn.Mir.fret));
              Buffer.add_string buf
                (Printf.sprintf
                   "  call void @%s(ptr noalias sret(%s) %%init.slot%d)\n"
                   (T.fn_symbol fn.Mir.fname)
                   (T.llvm_ty ctx fn.Mir.fret)
                   i);
              Buffer.add_string buf
                (Printf.sprintf "  %%init.val%d = load %s, ptr %%init.slot%d\n"
                   i
                   (T.llvm_ty ctx fn.Mir.fret)
                   i))
            else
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
                 "  br i1 %%bad.init%d, label %%panic.init%d, label \
                  %%ok.init%d, !prof !%d\n"
                 i i i (S.panic_weights env));
            Buffer.add_string buf (Printf.sprintf "panic.init%d:\n" i);
            Buffer.add_string buf "  call void @__va_panic_print_exit()\n";
            Buffer.add_string buf "  ret i32 101\n";
            Buffer.add_string buf (Printf.sprintf "ok.init%d:\n" i)))
        m.Mir.mfns;
      (match main.Mir.fret with
      | Hir.Ty_void | Hir.Ty_never ->
          Buffer.add_string buf
            (Printf.sprintf "  call void @%s()\n  ret i32 0\n" main_symbol)
      | Hir.Ty_error_union _ ->
          Buffer.add_string buf
            (Printf.sprintf
               "  %%result = call %s @%s()\n\
               \  %%tag = extractvalue %s %%result, 0\n\
               \  %%is.err = icmp ne i32 %%tag, 0\n\
               \  br i1 %%is.err, label %%main.err, label %%main.ok\n\
                main.err:\n\
               \  call void @__va_color_label(ptr @__va_str_main_error, i64 6, \
                i64 30)\n\
               \  ret i32 1\n\
                main.ok:\n\
               \  ret i32 0\n"
               (T.llvm_ty ctx main.Mir.fret)
               main_symbol
               (T.llvm_ty ctx main.Mir.fret))
      | Hir.Ty_int _ ->
          Buffer.add_string buf
            (Printf.sprintf "  %%result = call %s @%s()\n"
               (T.llvm_ty ctx main.Mir.fret)
               main_symbol);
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
      | Hir.Ty_vec _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
      | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error | Hir.Ty_join_handle _
      | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
      | Hir.Ty_invalid ->
          Buffer.add_string buf
            (Printf.sprintf "  call %s @%s()\n  ret i32 0\n"
               (T.llvm_ty ctx main.Mir.fret)
               main_symbol));
      Buffer.add_string buf "}\n";
      Buffer.contents buf

let extern_thunks (env : S.env) (m : Mir.module_) =
  let ctx = env.S.ctx in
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
          let va_args =
            List.concat_map
              (fun (i, ty) ->
                let value_text = List.nth va_args i in
                let value =
                  String.sub value_text
                    (String.length (T.llvm_ty ctx ty) + 1)
                    (String.length value_text
                    - String.length (T.llvm_ty ctx ty)
                    - 1)
                in
                if Abi.is_large_internal ctx ty then (
                  let slot = fresh () in
                  line
                    (Printf.sprintf "  %s = alloca %s" slot (T.llvm_ty ctx ty));
                  line
                    (Printf.sprintf "  store %s %s, ptr %s" (T.llvm_ty ctx ty)
                       value slot);
                  [ Printf.sprintf "ptr noalias readonly %s" slot ])
                else if Abi.is_two_word ty then (
                  (* C boundary keeps the aggregate descriptor; the
                     internal impl receives pointer and length pieces. *)
                  let ll = T.llvm_ty ctx ty in
                  let p = fresh () in
                  line
                    (Printf.sprintf "  %s = extractvalue %s %s, 0" p ll value);
                  let n = fresh () in
                  line
                    (Printf.sprintf "  %s = extractvalue %s %s, 1" n ll value);
                  [
                    Printf.sprintf "ptr %s" p;
                    Printf.sprintf "i%d %s" (T.ptr_bits ctx) n;
                  ])
                else [ value_text ])
              (List.mapi (fun i ty -> (i, ty)) param_tys)
          in
          let args = String.concat ", " va_args in
          let ret_ll = T.llvm_ty ctx fn.Mir.fret in
          let post = Buffer.create 512 in
          let pline s = Buffer.add_string post (s ^ "\n") in
          let impl_call =
            if Abi.is_large_internal ctx fn.Mir.fret then (
              line
                (Printf.sprintf "  %%result.slot = alloca %s"
                   (T.llvm_ty ctx fn.Mir.fret));
              Printf.sprintf
                "  call void @va.impl.%s(ptr noalias sret(%s) %%result.slot%s)\n\
                \  %%result = load %s, ptr %%result.slot\n"
                (T.sanitize fn.Mir.fname)
                (T.llvm_ty ctx fn.Mir.fret)
                (if args = "" then "" else ", " ^ args)
                (T.llvm_ty ctx fn.Mir.fret))
            else
              Printf.sprintf "  %%result = call %s @va.impl.%s(%s)\n"
                (T.llvm_ty ctx fn.Mir.fret)
                (T.sanitize fn.Mir.fname) args
          in
          let call, ret, panic_ret =
            match fn.Mir.fret with
            | Hir.Ty_void | Hir.Ty_never ->
                ( Printf.sprintf "  call void @va.impl.%s(%s)\n"
                    (T.sanitize fn.Mir.fname) args,
                  "  ret void\n",
                  "  ret void\n" )
            | _ when sret ->
                pline (Printf.sprintf "  store %s %%result, ptr %%sret" ret_ll);
                ( impl_call,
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
                    ( impl_call,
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
                    ( impl_call,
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
               \  br i1 %%bad, label %%panic, label %%ok, !prof !%d\n\
                panic:\n\
               \  call void @__va_panic_print_exit()\n\
                %sok:\n\
                %s}\n"
               (Abi.ret_decl_text ctx fn.Mir.fret)
               fn.Mir.fname
               (String.concat ", " !abi_params)
               (Buffer.contents pre) call (S.panic_weights env) panic_ret ret)
      | Some _ | None -> None)
    m.Mir.mfns

let emit_module ?source ?(debug_info = false) ?(sanitize = []) ~target
    (m : Mir.module_) =
  let ctx = T.make ~target m in
  let strings = Llvm_emit_collect.collect_strings ?source m in
  let local_names = List.map (fun (fn : Mir.fn) -> fn.Mir.fname) m.Mir.mfns in
  let flag_set_blocks, flag_set_fns = S.flag_set_context m.Mir.mfns in
  let env : S.env =
    {
      ctx;
      strings;
      local_fns = List.map (fun (fn : Mir.fn) -> (fn.Mir.fname, fn)) m.Mir.mfns;
      can_panic = S.can_panic_fns ctx m.Mir.mfns;
      frame_push = S.frame_push_fns ctx m.Mir.mfns;
      flag_set_blocks;
      flag_set_fns;
      source;
      pending_defs = Buffer.create 4096;
      tramp_counter = 0;
      debug = debug_info;
      sanitize_access =
        List.mem "address" sanitize || List.mem "undefined" sanitize;
      sanitize_thread = List.mem "thread" sanitize;
      dbg_next = 10;
      dbg_metas = [];
      prof_metas = [];
      panic_weights = None;
    }
  in
  let buf = Buffer.create 16384 in
  Buffer.add_string buf "; VA module\n";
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
           (Llvm_emit_collect.esc content)))
    strings;
  List.iter
    (fun (g : Mir.global) ->
      Buffer.add_string buf
        (Printf.sprintf "@va.global.%s = internal global %s %s\n"
           (T.sanitize g.Mir.gname) (T.llvm_ty ctx g.Mir.gty)
           (T.zero ctx g.Mir.gty)))
    m.Mir.mglobals;
  Buffer.add_char buf '\n';
  Buffer.add_string buf (Llvm_emit_runtime.emit ~sanitize target);
  List.iter (Buffer.add_string buf)
    (Llvm_emit_collect.collect_declarations ctx m local_names);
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
  List.iter (Buffer.add_string buf) (extern_thunks env m);
  let wrapper = main_wrapper env m in
  if wrapper <> "" then (
    Buffer.add_string buf wrapper;
    Buffer.add_char buf '\n';
    Buffer.add_string buf (Llvm_emit_start.emit target));
  List.iter
    (fun (id, text) ->
      Buffer.add_string buf (Printf.sprintf "!%d = %s\n" id text))
    (List.rev env.S.prof_metas);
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
