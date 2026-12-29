open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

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
          let expected_s, found_s = Hir_pp.mismatch_pair t he.ety in
          error ctx "E0303" a.arg_span
            ("argument type mismatch: expected " ^ expected_s ^ ", found "
           ^ found_s)
    | None -> ());
    {
      Hir.aname = Option.map (fun id -> id.Ast.name) a.arg_name;
      aspread = a.arg_spread;
      aexpr = he;
      aspan = a.arg_span;
    }
  in
  (* Passing an address (or a known pointer alias) to a call may mutate
     the target, so any earlier check on it no longer holds. *)
  List.iter
    (fun (a : Ast.arg) ->
      let rec root (e : Ast.expr) =
        match e.Ast.edesc with
        | Ast.Expr_name [ id ] -> Some id.Ast.name
        | Ast.Expr_field (r, _) | Ast.Expr_index (r, _) -> root r
        | _ -> None
      in
      match a.arg_expr.Ast.edesc with
      | Ast.Expr_unary (Ast.Addr, operand) -> (
          match root operand with
          | Some name -> invalidate_narrowing ctx env name
          | None -> ())
      | Ast.Expr_name [ id ] -> (
          match
            List.find_opt
              (fun (ptr, _, _, _) -> ptr = id.Ast.name)
              !(ctx.aliases)
          with
          | Some (_, target, _, _) ->
              let root_name =
                match String.index_opt target '.' with
                | Some i -> String.sub target 0 i
                | None -> target
              in
              invalidate_narrowing ctx env root_name
          | None -> ())
      | _ -> ())
    args;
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
                    "spread argument only allowed for a rest parameter";
                check_one a (Some ty)
            | [] -> (
                match rest_elem with
                | Some elem ->
                    if a.arg_spread then (
                      if positional_args <> args then
                        error ctx "E0302" a.arg_span
                          "spread must be the only rest argument";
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
  Typeck_mem_gate.check_call ctx env callee args span;
  match Typeck_call_fmt.is_fmt_callee ctx env callee with
  | Some member ->
      Typeck_call_fmt.check_fmt checker ctx env member args span ~check_expr
  | None -> (
      match Typeck_call_fmt.conversion_target ctx env callee with
      | Some target_ty -> (
          match args with
          | [ arg ] ->
              let harg = check_expr ctx env ~expected:None arg.arg_expr in
              Typeck_call_fmt.conversion_ok ctx span harg.ety target_ty;
              let hcallee =
                Typeck_call_fmt.mk Hir.Ty_type (Hir.Expr_type target_ty)
                  callee.espan
              in
              Typeck_call_fmt.mk target_ty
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
              Typeck_call_fmt.mk target_ty Hir.Expr_invalid span)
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
            Typeck_call_fmt.mk Hir.Ty_error
              (Hir.Expr_call
                 ( Hir.Call_normal,
                   Typeck_call_fmt.mk Hir.Ty_error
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
        | recv_ty
          when match recv_ty with
               | Hir.Ty_named path -> (
                   match T.struct_fields ctx path with
                   | Some fields ->
                       List.exists (fun f -> f.Hir.fname = id.name) fields
                   | None -> false)
               | Hir.Ty_record fields ->
                   List.exists (fun (n, _, _) -> n = id.name) fields
               | _ -> false ->
            (* A function-typed field is called as a value, not a method. *)
            None
        | recv_ty -> (
            (* A pointer-receiver method implicitly takes the
               receiver's address; that must not reach into an
               optional payload. *)
            let check_receiver (fn_ty : Hir.fn_ty) =
              match fn_ty.Hir.params with
              | (_, self_ty, _) :: _
                when self_ty = Hir.Ty_pointer recv_ty && through_optional recv
                ->
                  error_pointer_into_optional ctx recv.espan
              | (_, self_ty, _) :: _ when self_ty = Hir.Ty_pointer recv_ty -> (
                  match union_payload_place ctx env ~root_counts:true recv with
                  | Some kind -> error_pointer_into_union ctx recv.espan kind
                  | None -> ())
              | _ -> ()
            in
            (* A real imported method wins over the compiler surface
               table (backdrop/thread packages now define theirs). *)
            let has_cross_module_method =
              List.exists
                (fun (_module_id, members) ->
                  List.exists
                    (fun (m : Hir.member) ->
                      match (m.mem_kind, m.mem_ty, m.mem_vis) with
                      | Hir.Member_fn, Hir.Ty_fn fn_ty, Hir.Pub
                        when m.mem_name = id.name -> (
                          match fn_ty.Hir.params with
                          | (Some "self", self_ty, _) :: _ ->
                              T.assignable ctx recv_ty self_ty
                              || self_ty = Hir.Ty_pointer recv_ty
                              || recv_ty = Hir.Ty_pointer self_ty
                          | _ -> false)
                      | _ -> false)
                    members)
                ctx.user_modules
            in
            match
              if has_cross_module_method then None
              else T.method_ty ctx recv_ty id.name
            with
            | Some (Hir.Ty_fn fn_ty) ->
                check_receiver fn_ty;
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
                  (Typeck_call_fmt.mk fn_ty.Hir.ret
                     (Hir.Expr_call
                        ( Hir.Call_method,
                          Typeck_call_fmt.mk (Hir.Ty_fn fn_ty)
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
                            check_receiver fn_ty;
                            let hargs =
                              check_args_against ctx env span fn_ty args
                                ~check_expr ~skip_first:true
                            in
                            Some
                              (Typeck_call_fmt.mk fn_ty.Hir.ret
                                 (Hir.Expr_call
                                    ( Hir.Call_method,
                                      Typeck_call_fmt.mk (Hir.Ty_fn fn_ty)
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
                | None -> (
                    (* Cross-module method: a pub free function in an
                       imported module whose first parameter is [self]
                       of the receiver type. Identity is the defining
                       module, carried in the field name for MIR. *)
                    let candidates =
                      List.concat_map
                        (fun (module_id, members) ->
                          List.filter_map
                            (fun (m : Hir.member) ->
                              match (m.mem_kind, m.mem_ty, m.mem_vis) with
                              | Hir.Member_fn, Hir.Ty_fn fn_ty, Hir.Pub
                                when m.mem_name = id.name -> (
                                  match fn_ty.Hir.params with
                                  | (Some "self", self_ty, _) :: _
                                    when T.assignable ctx recv_ty self_ty
                                         || self_ty = Hir.Ty_pointer recv_ty
                                         || recv_ty = Hir.Ty_pointer self_ty ->
                                      Some (module_id, fn_ty)
                                  | _ -> None)
                              | _ -> None)
                            members)
                        ctx.user_modules
                    in
                    match candidates with
                    | (module_id, fn_ty) :: _ ->
                        check_receiver fn_ty;
                        let hargs =
                          check_args_against ctx env span fn_ty args ~check_expr
                            ~skip_first:true
                        in
                        Some
                          (Typeck_call_fmt.mk fn_ty.Hir.ret
                             (Hir.Expr_call
                                ( Hir.Call_method,
                                  Typeck_call_fmt.mk (Hir.Ty_fn fn_ty)
                                    (Hir.Expr_field
                                       (hrecv, module_id ^ "\x00" ^ id.name))
                                    callee.espan,
                                  {
                                    Hir.aname = None;
                                    aspread = false;
                                    aexpr = hrecv;
                                    aspan = recv.espan;
                                  }
                                  :: hargs ))
                             span)
                    | [] -> None))))
    | _ -> None
  in
  match method_attempt with
  | Some result -> result
  | None -> (
      let hcallee =
        check_expr
          { ctx with direct_builtin_call = true }
          env ~expected:None callee
      in
      let callee_kind =
        match callee.edesc with
        | Ast.Expr_name [ id ] -> (
            match Name_res.lookup env id.name with
            | Some sym when sym.skind = Name_res.Extern_fn ->
                if ctx.unsafe_depth = 0 then
                  error ctx "E0400" span
                    ("call to extern function `" ^ id.name
                   ^ "` requires an unsafe block");
                Hir.Call_extern
            | _ -> Hir.Call_normal)
        | _ -> Hir.Call_normal
      in
      (* Comptime parameter arguments must be compile-time evaluable,
         however the callee was reached: direct, aliased, imported, or
         method. The callee type carries the comptime flags. *)
      (match hcallee.ety with
      | Hir.Ty_fn fn_ty ->
          List.iteri
            (fun i (a : Ast.arg) ->
              let param =
                match a.arg_name with
                | Some nid ->
                    List.find_opt
                      (fun (n, _, _) -> n = Some nid.name)
                      fn_ty.Hir.params
                | None -> List.nth_opt fn_ty.Hir.params i
              in
              match param with
              | Some (Some n, _, _) when List.mem n fn_ty.Hir.comptime_params
                -> (
                  match
                    ( a.arg_expr.Ast.edesc,
                      Typeck_stmt_const.eval_const_init ctx a.arg_expr )
                  with
                  | Ast.Expr_name [ id ], _
                    when List.mem id.name ctx.current_comptime_params ->
                      ()
                  | _, Ok _ -> ()
                  | _, Error reason ->
                      error ctx "E0318" a.arg_span
                        (match reason with
                        | Some msg ->
                            "argument for comptime parameter `" ^ n
                            ^ "` cannot be computed at compile time: " ^ msg
                        | None ->
                            "argument for comptime parameter `" ^ n
                            ^ "` must be compile-time evaluable"))
              | _ -> ())
            args
      | _ -> ());
      match hcallee.ety with
      | Hir.Ty_fn fn_ty ->
          (* thread.spawn / thread.scope return-type refinement *)
          let is_thread member =
            let head_is_thread head =
              match Name_res.lookup env head with
              | Some sym -> sym.sty = Hir.Ty_module "thread"
              | None -> List.assoc_opt head ctx.import_aliases = Some "thread"
            in
            match callee.edesc with
            | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, m) ->
                head_is_thread id.name && m.name = member
            | Ast.Expr_name [ a; b ] -> head_is_thread a.name && b.name = member
            | _ -> false
          in
          if
            (is_thread "spawn" || is_thread "scope")
            && not
                 ((ctx.target.Va_base.Target.arch = Va_base.Target.X86_64
                  || ctx.target.Va_base.Target.arch = Va_base.Target.Aarch64)
                 && ctx.target.Va_base.Target.os = Va_base.Target.Linux)
          then
            error ctx "E0300" span
              "threads are only supported on Linux x86_64 and aarch64 for now. \
               This target has no thread runtime yet, so thread.spawn and \
               thread.scope cannot run here";
          if is_thread "spawn" then (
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
            Typeck_race.check_spawn ctx env span
              (List.map (fun (a : Hir.arg) -> a.aexpr) hargs);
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
                  comptime_params = [];
                }
            in
            Typeck_call_fmt.mk (Hir.Ty_join_handle inner)
              (Hir.Expr_call
                 (Hir.Call_normal, { hcallee with Hir.ety = callee_ty }, hargs))
              span)
          else if is_thread "scope" then
            let ctx =
              { ctx with thread_scope_depth = ctx.thread_scope_depth + 1 }
            in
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
              | { Hir.aexpr; _ } :: _ -> aexpr.Hir.ety
              | [] -> Hir.Ty_void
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
                  comptime_params = [];
                }
            in
            Typeck_call_fmt.mk ret
              (Hir.Expr_call
                 (Hir.Call_normal, { hcallee with Hir.ety = callee_ty }, hargs))
              span
          else
            let hargs =
              check_args_against ctx env span fn_ty args ~check_expr
                ~skip_first:false
            in
            Typeck_call_fmt.mk fn_ty.Hir.ret
              (Hir.Expr_call (callee_kind, hcallee, hargs))
              span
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
          Typeck_call_fmt.mk Hir.Ty_invalid
            (Hir.Expr_call (callee_kind, hcallee, hargs))
            span
      | t ->
          error ctx "E0301" callee.espan
            ("value of type " ^ Hir_pp.ty_to_string t ^ " is not callable");
          Typeck_call_fmt.mk Hir.Ty_invalid Hir.Expr_invalid span)
