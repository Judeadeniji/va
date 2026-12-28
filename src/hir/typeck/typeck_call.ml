open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let mk ety edesc espan : Hir.expr = { Hir.ety; edesc; espan }
let path_names path = List.map (fun (id : Ast.ident) -> id.name) path

let is_fmt_callee ctx env (callee : Ast.expr) =
  let names =
    match callee.edesc with
    | Ast.Expr_name path -> Some (path_names path)
    | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, member) ->
        Some [ id.name; member.name ]
    | _ -> None
  in
  match names with
  | Some [ head; member ] ->
      let is_fmt =
        head = "fmt"
        ||
        match Name_res.lookup env head with
        | Some sym -> sym.sty = Hir.Ty_module "fmt"
        | None -> false
      in
      if
        is_fmt
        && List.mem member
             [
               "print";
               "println";
               "eprint";
               "eprintln";
               "write";
               "writeln";
               "buf_print";
               "frame_print";
               "alloc_print";
             ]
      then Some member
      else None
  | _ -> None

let check_fmt checker ctx env member args span ~check_expr =
  let template_arg, rest_args =
    match member with
    | "write" | "writeln" -> (
        match args with
        | writer :: template :: rest -> (Some (writer, template), rest)
        | _ -> (None, args))
    | "buf_print" | "alloc_print" -> (
        match args with
        | first :: template :: rest -> (Some (first, template), rest)
        | _ -> (None, args))
    | _ -> (
        match args with
        | template :: rest -> (Some (template, template), rest)
        | [] -> (None, []))
  in
  let hargs =
    List.map
      (fun (a : Ast.arg) ->
        {
          Hir.aname = Option.map (fun id -> id.Ast.name) a.arg_name;
          aspread = a.arg_spread;
          aexpr = check_expr ctx env ~expected:None a.arg_expr;
          aspan = a.arg_span;
        })
      args
  in
  ignore checker;
  (match template_arg with
  | None ->
      error ctx "E0310" span ("fmt." ^ member ^ " needs a template argument")
  | Some (_, template) -> (
      match template.Ast.arg_expr.edesc with
      | Ast.Expr_literal lit -> (
          match Typeck_fmt.decode_string_literal lit.ltext with
          | Some contents ->
              let positional =
                match rest_args with
                | [
                 { Ast.arg_expr = { Ast.edesc = Ast.Expr_list elems; _ }; _ };
                ] ->
                    List.map
                      (fun e -> (check_expr ctx env ~expected:None e).ety)
                      elems
                | _ ->
                    List.map
                      (fun (a : Ast.arg) ->
                        (check_expr ctx env ~expected:None a.arg_expr).ety)
                      rest_args
              in
              Typeck_fmt.validate ctx template.arg_span ~template:contents
                ~positional ~named:(fun name ->
                  Option.map
                    (fun sym -> sym.Name_res.sty)
                    (Name_res.lookup env name))
          | None -> ())
      | _ -> ()));
  let ret =
    match member with
    | "frame_print" -> Hir.Ty_str
    | "buf_print" -> Hir.Ty_error_union (Hir.Ty_str, [ [ "mem"; "AllocError" ] ])
    | "alloc_print" ->
        Hir.Ty_error_union
          (Hir.Ty_named [ "collections"; "String" ], [ [ "mem"; "AllocError" ] ])
    | _ -> Hir.Ty_error_union (Hir.Ty_void, [ [ "io"; "IoError" ] ])
  in
  let callee =
    mk
      (Hir.Ty_fn { Hir.params = []; ret; variadic = true })
      (Hir.Expr_name [ "fmt"; member ])
      span
  in
  mk ret (Hir.Expr_call (Hir.Call_fmt, callee, hargs)) span

let conversion_target ctx env (callee : Ast.expr) =
  match callee.edesc with
  | Ast.Expr_type ty -> Some (T.resolve_ty ctx ty)
  | Ast.Expr_name [ id ]
    when match Name_res.lookup env id.name with
         | Some { Name_res.sty = Hir.Ty_fn _; _ } -> false
         | _ -> true -> (
      match
        List.find_opt
          (fun name -> name = id.name)
          [
            "i8";
            "i16";
            "i32";
            "i64";
            "isize";
            "u8";
            "u16";
            "u32";
            "u64";
            "usize";
            "f32";
            "f64";
            "bool";
            "char";
            "str";
          ]
      with
      | Some _ ->
          Some
            (T.resolve_ty ctx
               { Ast.tdesc = Ast.Ty_name [ id ]; tspan = callee.espan })
      | None ->
          if
            List.exists (fun (n, _, _) -> n = id.name) ctx.decls.structs
            || List.exists (fun (n, _, _, _) -> n = id.name) ctx.decls.enums
            || List.mem_assoc id.name ctx.decls.aliases
          then
            Some
              (T.resolve_ty ctx
                 { Ast.tdesc = Ast.Ty_name [ id ]; tspan = callee.espan })
          else None)
  | _ -> None

let conversion_ok ctx span src dst =
  let ok =
    T.assignable ctx src dst
    || (T.is_numeric src && T.is_numeric dst)
    || (src = Hir.Ty_bool && T.is_int dst)
    || (T.is_int src && dst = Hir.Ty_bool)
    || (src = Hir.Ty_char && T.is_int dst)
    || (T.is_int src && dst = Hir.Ty_char)
    ||
    match (src, dst) with
    | Hir.Ty_str, Hir.Ty_slice (Hir.Ty_int Hir.U8, true) -> true
    | Hir.Ty_str, Hir.Ty_slice (Hir.Ty_int Hir.U8, false) ->
        (* D-TYP-7: str is immutable; a mutable byte view would alias
           read-only storage. *)
        error ctx "E0307" span
          "cannot convert str to a mutable []u8 slice (D-TYP-6/D-TYP-7)";
        true
    | Hir.Ty_slice (Hir.Ty_int Hir.U8, _), Hir.Ty_str ->
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span
            "unchecked bytes-to-str conversion requires an unsafe block \
             (D-SAF-12)";
        true
    | Hir.Ty_pointer _, Hir.Ty_pointer _
    | Hir.Ty_many_pointer _, Hir.Ty_pointer _
    | Hir.Ty_pointer _, Hir.Ty_many_pointer _ ->
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span
            "pointer conversion requires an unsafe block (D-SAF-12)";
        true
    | Hir.Ty_named _, Hir.Ty_int _ -> true
    | Hir.Ty_int _, Hir.Ty_named _ -> true
    | Hir.Ty_slice _, Hir.Ty_many_pointer _ -> true
    | Hir.Ty_array _, Hir.Ty_slice _ -> true
    | _ -> false
  in
  if not ok then
    error ctx "E0317" span
      ("cannot convert " ^ Hir_pp.ty_to_string src ^ " to "
     ^ Hir_pp.ty_to_string dst ^ " (D-TYP-12)")

let check_args_against ctx env span (fn_ty : Hir.fn_ty) args ~check_expr
    ~skip_first =
  let params =
    if skip_first then
      match fn_ty.Hir.params with _ :: rest -> rest | [] -> []
    else fn_ty.Hir.params
  in
  let fixed, rest =
    List.partition (fun (_, _, is_rest) -> not is_rest) params
  in
  let rest_elem =
    match rest with
    | [ (_, Hir.Ty_slice (elem, _), _) ] -> Some elem
    | _ -> None
  in
  let total_args = List.length args in
  (* Bind first, check in written order: D-SYN-9 evaluates arguments left
     to right as written, while named arguments bind by parameter name.
     HIR keeps written order; MIR reorders values into parameter order. *)
  let consumed = ref [] in
  List.iter
    (fun (a : Ast.arg) ->
      match a.arg_name with
      | Some id -> (
          let name = id.Ast.name in
          if List.mem name !consumed then
            error ctx "E0302" a.arg_span
              ("duplicate named argument `" ^ name ^ "`");
          match
            List.find_opt (fun (pname, _, _) -> pname = Some name) fixed
          with
          | Some _ -> consumed := name :: !consumed
          | None ->
              error ctx "E0302" a.arg_span ("no parameter named `" ^ name ^ "`")
          )
      | None -> ())
    args;
  let remaining =
    ref
      (List.filter
         (fun (pname, _, _) ->
           match pname with
           | Some n -> not (List.mem n !consumed)
           | None -> true)
         fixed)
  in
  let positional_args =
    List.filter (fun (a : Ast.arg) -> a.arg_name = None) args
  in
  let too_many_reported = ref false in
  let check_one (a : Ast.arg) expected =
    let he : Hir.expr = check_expr ctx env ~expected a.arg_expr in
    (match expected with
    | Some t ->
        if not (T.assignable ctx he.ety t) then
          error ctx "E0303" a.arg_span
            ("argument type mismatch: expected " ^ Hir_pp.ty_to_string t
           ^ ", found " ^ Hir_pp.ty_to_string he.ety)
    | None -> ());
    {
      Hir.aname = Option.map (fun id -> id.Ast.name) a.arg_name;
      aspread = a.arg_spread;
      aexpr = he;
      aspan = a.arg_span;
    }
  in
  let hargs =
    List.map
      (fun (a : Ast.arg) ->
        match a.arg_name with
        | Some id -> (
            match
              List.find_opt
                (fun (pname, _, _) -> pname = Some id.Ast.name)
                fixed
            with
            | Some (_, ty, _) -> check_one a (Some ty)
            | None -> check_one a None)
        | None -> (
            match !remaining with
            | (_, ty, _) :: prest ->
                remaining := prest;
                if a.arg_spread then
                  error ctx "E0302" a.arg_span
                    "spread argument only allowed for a rest parameter \
                     (D-FUN-5)";
                check_one a (Some ty)
            | [] -> (
                match rest_elem with
                | Some elem ->
                    if a.arg_spread then (
                      if positional_args <> args then
                        error ctx "E0302" a.arg_span
                          "spread must be the only rest argument (D-FUN-5)";
                      let he = check_expr ctx env ~expected:None a.arg_expr in
                      (match he.ety with
                      | Hir.Ty_slice (e, _) | Hir.Ty_array (_, e) ->
                          if not (T.assignable ctx e elem) then
                            error ctx "E0303" a.arg_span
                              "spread slice element type mismatch"
                      | t ->
                          error ctx "E0303" a.arg_span
                            ("spread of non-slice type " ^ Hir_pp.ty_to_string t));
                      {
                        Hir.aname = None;
                        aspread = true;
                        aexpr = he;
                        aspan = a.arg_span;
                      })
                    else check_one a (Some elem)
                | None ->
                    if fn_ty.Hir.variadic then check_one a None
                    else (
                      if not !too_many_reported then (
                        too_many_reported := true;
                        error ctx "E0302" span
                          ("too many arguments: expected "
                          ^ string_of_int (List.length fixed)
                          ^ ", got " ^ string_of_int total_args));
                      check_one a None))))
      args
  in
  if !remaining <> [] then
    error ctx "E0302" span
      ("too few arguments: expected "
      ^ string_of_int (List.length fixed)
      ^ ", got " ^ string_of_int total_args);
  hargs

let rec check checker ctx env ~expected (callee : Ast.expr) args span
    ~check_expr =
  match is_fmt_callee ctx env callee with
  | Some member -> check_fmt checker ctx env member args span ~check_expr
  | None -> (
      match conversion_target ctx env callee with
      | Some target_ty -> (
          match args with
          | [ arg ] ->
              let harg = check_expr ctx env ~expected:None arg.arg_expr in
              conversion_ok ctx span harg.ety target_ty;
              let hcallee =
                mk Hir.Ty_type (Hir.Expr_type target_ty) callee.espan
              in
              mk target_ty
                (Hir.Expr_call
                   ( Hir.Call_conversion,
                     hcallee,
                     [
                       {
                         Hir.aname = None;
                         aspread = false;
                         aexpr = harg;
                         aspan = arg.arg_span;
                       };
                     ] ))
                span
          | _ ->
              error ctx "E0302" span "conversion T(x) takes one argument";
              mk target_ty Hir.Expr_invalid span)
      | None ->
          (* error.Context(...) constructor (D-ERR-6) *)
          let is_error_context =
            match callee.edesc with
            | Ast.Expr_name [ a; b ] -> a.name = "error" && b.name = "Context"
            | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ a ]; _ }, b) ->
                a.name = "error" && b.name = "Context"
            | _ -> false
          in
          if is_error_context then
            let hargs =
              List.map
                (fun (a : Ast.arg) ->
                  {
                    Hir.aname = None;
                    aspread = false;
                    aexpr = check_expr ctx env ~expected:None a.arg_expr;
                    aspan = a.arg_span;
                  })
                args
            in
            mk Hir.Ty_error
              (Hir.Expr_call
                 ( Hir.Call_normal,
                   mk Hir.Ty_error
                     (Hir.Expr_name [ "error"; "Context" ])
                     callee.espan,
                   hargs ))
              span
          else
            check_general checker ctx env ~expected callee args span ~check_expr
      )

and check_general checker ctx env ~expected callee args span ~check_expr =
  ignore expected;
  (* Method sugar: recv.method(args) *)
  let method_attempt =
    match callee.edesc with
    | Ast.Expr_field (recv, id) -> (
        let hrecv = check_expr ctx env ~expected:None recv in
        match hrecv.ety with
        | Hir.Ty_module _ -> None
        | recv_ty -> (
            match T.method_ty ctx recv_ty id.name with
            | Some (Hir.Ty_fn fn_ty) ->
                let hargs =
                  {
                    Hir.aname = None;
                    aspread = false;
                    aexpr = hrecv;
                    aspan = recv.espan;
                  }
                  :: check_args_against ctx env span fn_ty args ~check_expr
                       ~skip_first:false
                in
                Some
                  (mk fn_ty.Hir.ret
                     (Hir.Expr_call
                        ( Hir.Call_method,
                          mk (Hir.Ty_fn fn_ty)
                            (Hir.Expr_field (hrecv, id.name))
                            callee.espan,
                          hargs ))
                     span)
            | Some _ -> None
            | None -> (
                (* Free function with self first parameter (D-FUN-4/6). *)
                match Name_res.lookup_module env id.name with
                | Some sym -> (
                    match sym.sty with
                    | Hir.Ty_fn fn_ty -> (
                        match fn_ty.Hir.params with
                        | (_, self_ty, _) :: _
                          when T.assignable ctx recv_ty self_ty
                               || self_ty = Hir.Ty_pointer recv_ty
                               || recv_ty = Hir.Ty_pointer self_ty ->
                            let hargs =
                              check_args_against ctx env span fn_ty args
                                ~check_expr ~skip_first:true
                            in
                            Some
                              (mk fn_ty.Hir.ret
                                 (Hir.Expr_call
                                    ( Hir.Call_method,
                                      mk (Hir.Ty_fn fn_ty)
                                        (Hir.Expr_field (hrecv, id.name))
                                        callee.espan,
                                      {
                                        Hir.aname = None;
                                        aspread = false;
                                        aexpr = hrecv;
                                        aspan = recv.espan;
                                      }
                                      :: hargs ))
                                 span)
                        | _ -> None)
                    | _ -> None)
                | None -> None)))
    | _ -> None
  in
  match method_attempt with
  | Some result -> result
  | None -> (
      let hcallee = check_expr ctx env ~expected:None callee in
      let callee_kind =
        match callee.edesc with
        | Ast.Expr_name [ id ] -> (
            match Name_res.lookup env id.name with
            | Some sym when sym.skind = Name_res.Extern_fn ->
                if ctx.unsafe_depth = 0 then
                  error ctx "E0400" span
                    ("call to extern function `" ^ id.name
                   ^ "` requires an unsafe block (D-SAF-12)");
                Hir.Call_extern
            | _ -> Hir.Call_normal)
        | _ -> Hir.Call_normal
      in
      (match callee.edesc with
      | Ast.Expr_name [ id ] -> (
          match List.assoc_opt id.name ctx.comptime_params with
          | Some names ->
              List.iteri
                (fun i (a : Ast.arg) ->
                  let param_name =
                    match a.arg_name with
                    | Some nid -> Some nid.name
                    | None -> (
                        match hcallee.ety with
                        | Hir.Ty_fn fn_ty -> (
                            match List.nth_opt fn_ty.Hir.params i with
                            | Some (Some n, _, _) -> Some n
                            | _ -> None)
                        | _ -> None)
                  in
                  match param_name with
                  | Some n when List.mem n names -> (
                      match
                        ( a.arg_expr.Ast.edesc,
                          Typeck_comptime.eval ~consts:ctx.comptime_consts
                            ~fns:ctx.comptime_fns a.arg_expr )
                      with
                      | Ast.Expr_name [ id ], _
                        when List.mem id.name ctx.current_comptime_params ->
                          (* Specialization propagates: the enclosing
                             comptime parameter is known at its own
                             call sites. *)
                          ()
                      | _, Some _ -> ()
                      | _, None ->
                          error ctx "E0318" a.arg_span
                            ("argument for comptime parameter `" ^ n
                           ^ "` must be compile-time evaluable (D-MET-1)"))
                  | _ -> ())
                args
          | None -> ())
      | _ -> ());
      match hcallee.ety with
      | Hir.Ty_fn fn_ty ->
          (* thread.spawn / thread.scope return-type refinement *)
          let is_thread member =
            match callee.edesc with
            | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, m) ->
                id.name = "thread" && m.name = member
            | Ast.Expr_name [ a; b ] -> a.name = "thread" && b.name = member
            | _ -> false
          in
          if is_thread "spawn" then
            let hargs =
              List.map
                (fun (a : Ast.arg) ->
                  {
                    Hir.aname = None;
                    aspread = a.arg_spread;
                    aexpr = check_expr ctx env ~expected:None a.arg_expr;
                    aspan = a.arg_span;
                  })
                args
            in
            let inner =
              match hargs with
              | { Hir.aexpr = { Hir.ety = Hir.Ty_fn f; _ }; _ } :: _ ->
                  f.Hir.ret
              | _ -> Hir.Ty_void
            in
            let callee_ty =
              Hir.Ty_fn
                {
                  Hir.params =
                    List.mapi
                      (fun i (a : Hir.arg) ->
                        ( Some (if i = 0 then "f" else "args"),
                          a.Hir.aexpr.ety,
                          false ))
                      hargs;
                  ret = Hir.Ty_join_handle inner;
                  variadic = false;
                }
            in
            mk (Hir.Ty_join_handle inner)
              (Hir.Expr_call
                 (Hir.Call_normal, { hcallee with Hir.ety = callee_ty }, hargs))
              span
          else if is_thread "scope" then
            let hargs =
              List.map
                (fun (a : Ast.arg) ->
                  {
                    Hir.aname = None;
                    aspread = a.arg_spread;
                    aexpr = check_expr ctx env ~expected:None a.arg_expr;
                    aspan = a.arg_span;
                  })
                args
            in
            let ret =
              match hargs with
              | { Hir.aexpr = { Hir.ety = Hir.Ty_fn f; _ }; _ } :: _ ->
                  f.Hir.ret
              | _ -> Hir.Ty_void
            in
            let callee_ty =
              Hir.Ty_fn
                {
                  Hir.params =
                    List.map
                      (fun (a : Hir.arg) -> (Some "f", a.Hir.aexpr.ety, false))
                      hargs;
                  ret;
                  variadic = false;
                }
            in
            mk ret
              (Hir.Expr_call
                 (Hir.Call_normal, { hcallee with Hir.ety = callee_ty }, hargs))
              span
          else
            let hargs =
              check_args_against ctx env span fn_ty args ~check_expr
                ~skip_first:false
            in
            mk fn_ty.Hir.ret (Hir.Expr_call (callee_kind, hcallee, hargs)) span
      | Hir.Ty_invalid ->
          let hargs =
            List.map
              (fun (a : Ast.arg) ->
                {
                  Hir.aname = None;
                  aspread = a.arg_spread;
                  aexpr = check_expr ctx env ~expected:None a.arg_expr;
                  aspan = a.arg_span;
                })
              args
          in
          mk Hir.Ty_invalid (Hir.Expr_call (callee_kind, hcallee, hargs)) span
      | t ->
          error ctx "E0301" callee.espan
            ("value of type " ^ Hir_pp.ty_to_string t ^ " is not callable");
          mk Hir.Ty_invalid Hir.Expr_invalid span)
