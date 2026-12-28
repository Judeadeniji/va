open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let mk = Typeck_expr_common.mk
let invalid = Typeck_expr_common.invalid
let literal_kind = Typeck_expr_common.literal_kind
let check_assignable = Typeck_expr_common.check_assignable

let rec check checker ctx env ~expected (e : Ast.expr) : Hir.expr =
  let span = e.espan in
  match e.edesc with
  | Ast.Expr_literal lit -> check_literal ctx ~expected lit span
  | Ast.Expr_null ->
      let ty =
        match expected with
        | Some (Hir.Ty_optional _ as t) -> t
        | Some t -> t
        | None -> Hir.Ty_null
      in
      mk ty Hir.Expr_null span
  | Ast.Expr_name path -> Typeck_name.check_name ctx env path span
  | Ast.Expr_dot_shorthand id -> (
      match expected with
      | Some (Hir.Ty_named path as ty) ->
          let known =
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.exists (fun v -> v.Hir.vname = id.name) variants
            | None -> (
                match builtin_variants path with
                | Some vs -> List.mem id.name vs
                | None -> false)
          in
          if not known then
            error ctx "E0203" span
              ("`" ^ id.name ^ "` is not a variant of " ^ Hir_pp.ty_to_string ty);
          mk ty (Hir.Expr_dot_shorthand id.name) span
      | _ ->
          error ctx "E0203" span
            ("dot shorthand `." ^ id.name ^ "` needs an expected enum type");
          mk Hir.Ty_invalid (Hir.Expr_dot_shorthand id.name) span)
  | Ast.Expr_unary (op, x) ->
      Typeck_ops.check_unary ctx env ~expected op x span
        ~check_expr:(check checker)
  | Ast.Expr_binary (op, a, b) ->
      Typeck_ops.check_binary ctx env ~expected op a b span
        ~check_expr:(check checker)
  | Ast.Expr_range (a, b, incl) ->
      let ea = Option.map (check checker ctx env ~expected:None) a in
      let eb =
        Option.map
          (check checker ctx env
             ~expected:(Option.map (fun (x : Hir.expr) -> x.ety) ea))
          b
      in
      let elem =
        match (ea, eb) with
        | Some x, _ -> x.ety
        | None, Some y -> y.ety
        | None, None -> Hir.Ty_int Hir.I32
      in
      mk (Hir.Ty_range elem) (Hir.Expr_range (ea, eb, incl)) span
  | Ast.Expr_call (callee, args) ->
      Typeck_call.check checker ctx env ~expected callee args span
        ~check_expr:(check checker)
  | Ast.Expr_field (recv, id) ->
      Typeck_name.check_field ctx env recv id span ~check_expr:(check checker)
  | Ast.Expr_tuple_index (x, index) ->
      let hx = check checker ctx env ~expected:None x in
      let idx = Option.value (int_of_string_opt index) ~default:(-1) in
      let ty =
        match hx.ety with
        | Hir.Ty_tuple elems when idx >= 0 && idx < List.length elems ->
            List.nth elems idx
        | Hir.Ty_tuple _ | Hir.Ty_range _ ->
            error ctx "E0313" span ("tuple index " ^ index ^ " out of bounds");
            Hir.Ty_invalid
        | t ->
            error ctx "E0313" span
              ("tuple index on non-tuple type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_tuple_index (hx, idx)) span
  | Ast.Expr_index (x, i) ->
      let hx = check checker ctx env ~expected:None x in
      let hi =
        check checker ctx env ~expected:(Some (Hir.Ty_int Hir.Usize)) i
      in
      if not (T.is_int hi.ety) then
        error ctx "E0313" i.espan
          ("index must be an integer, found " ^ Hir_pp.ty_to_string hi.ety);
      let ty =
        match hx.ety with
        | Hir.Ty_slice (elem, _) -> elem
        | Hir.Ty_array (_, elem) -> elem
        | Hir.Ty_str -> Hir.Ty_int Hir.U8
        | Hir.Ty_many_pointer elem | Hir.Ty_sentinel_pointer (_, elem) ->
            if ctx.unsafe_depth = 0 then
              error ctx "E0400" span
                "indexing a raw pointer requires an unsafe block (D-SAF-12)";
            elem
        | Hir.Ty_pointer elem -> elem
        | t ->
            error ctx "E0313" span ("cannot index type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_index (hx, hi)) span
  | Ast.Expr_slice (x, a, b, incl) ->
      let hx = check checker ctx env ~expected:None x in
      let ha = Option.map (check checker ctx env ~expected:None) a in
      let hb = Option.map (check checker ctx env ~expected:None) b in
      let ty =
        match hx.ety with
        | Hir.Ty_slice _ as t -> t
        | Hir.Ty_array (_, elem) -> Hir.Ty_slice (elem, false)
        | Hir.Ty_str -> Hir.Ty_str
        | t ->
            error ctx "E0313" span ("cannot slice type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_slice (hx, ha, hb, incl)) span
  | Ast.Expr_propagate x ->
      let hx = check checker ctx env ~expected:None x in
      let ty =
        match hx.ety with
        | Hir.Ty_error_union (success, set) ->
            if ctx.in_defer then
              error ctx "E0311" span
                "postfix `?` is not allowed inside defer (D-ERR-9)";
            (match ctx.ret_ty with
            | Some (Hir.Ty_error_union (_, ret_set)) ->
                if
                  ret_set <> []
                  && not (List.for_all (fun e -> List.mem e ret_set) set)
                then
                  error ctx "E0311" span
                    "propagated error set is not contained in the enclosing \
                     function's error set (D-ERR-3)"
            | Some _ ->
                error ctx "E0311" span
                  "postfix `?` requires the enclosing function to return an \
                   error union T | E (D-ERR-3)"
            | None ->
                error ctx "E0311" span
                  "postfix `?` outside a function returning T | E");
            success
        | t ->
            error ctx "E0311" span
              ("postfix `?` on non-error-union type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_propagate hx) span
  | Ast.Expr_unwrap_optional x ->
      let hx = check checker ctx env ~expected:None x in
      let ty =
        match hx.ety with
        | Hir.Ty_optional inner -> inner
        | t ->
            error ctx "E0312" span
              ("`.?` unwrap on non-optional type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      mk ty (Hir.Expr_unwrap_optional hx) span
  | Ast.Expr_list elems ->
      Typeck_ops.check_list ctx env ~expected elems span
        ~check_expr:(check checker)
  | Ast.Expr_record (name, fields) ->
      Typeck_ops.check_record ctx env ~expected name fields span
        ~check_expr:(check checker)
  | Ast.Expr_block block ->
      let hb = checker.block ctx env ~expected block in
      mk hb.Hir.bty (Hir.Expr_block hb) span
  | Ast.Expr_if ife ->
      Typeck_control.check_if checker ctx env ~expected ife span
        ~check_expr:(check checker)
  | Ast.Expr_switch (scrut, arms) ->
      Typeck_control.check_switch checker ctx env ~expected scrut arms span
        ~check_expr:(check checker)
  | Ast.Expr_while (label, cond, capture, body) ->
      Typeck_control.check_while checker ctx env label cond capture body span
        ~check_expr:(check checker)
  | Ast.Expr_closure (sig_, body) ->
      Typeck_control.check_closure checker ctx env ~expected sig_ body span
        ~check_expr:(check checker)
  | Ast.Expr_intrinsic (id, args) ->
      Typeck_ops.check_intrinsic ctx env ~expected id args span
        ~check_expr:(check checker)
  | Ast.Expr_type ty ->
      let hty = T.resolve_ty ctx ty in
      mk Hir.Ty_type (Hir.Expr_type hty) span
  | Ast.Expr_unsafe block ->
      let hb =
        checker.block
          { ctx with unsafe_depth = ctx.unsafe_depth + 1 }
          env ~expected block
      in
      mk hb.Hir.bty (Hir.Expr_unsafe hb) span
  | Ast.Expr_comptime block -> (
      let hb =
        checker.block { ctx with in_comptime = true } env ~expected block
      in
      (* Fold evaluable comptime blocks to literals (D-MET-1). *)
      match
        Typeck_comptime.eval ~consts:ctx.comptime_consts ~fns:ctx.comptime_fns
          { Ast.edesc = Ast.Expr_comptime block; espan = span }
      with
      | Some (Typeck_comptime.VInt n) ->
          let ty =
            match expected with
            | Some (Hir.Ty_int _ as t) -> t
            | _ -> Hir.Ty_int Hir.I32
          in
          mk ty (Hir.Expr_literal (Hir.Lit_int, Int64.to_string n)) span
      | Some (Typeck_comptime.VBool b) ->
          mk Hir.Ty_bool
            (Hir.Expr_literal (Hir.Lit_bool, string_of_bool b))
            span
      | Some value -> (
          match hir_of_comptime_value ~expected hb.Hir.bty value span with
          | Some e -> e
          | None ->
              error ctx "E0318" span
                "comptime block result is not compile-time representable \
                 (D-MET-1)";
              mk hb.Hir.bty (Hir.Expr_comptime hb) span)
      | None ->
          (* Deferred only when the block references a comptime parameter
             of the enclosing function, whose value is known at each
             specialized call site (D-MET-1). Anything else (runtime
             values, mutable globals, extern calls, division by zero)
             is a compile error, never runtime evaluation. *)
          let references_comptime_param =
            let found = ref false in
            let rec walk_expr (e : Ast.expr) =
              (match e.edesc with
              | Ast.Expr_name [ id ]
                when List.mem id.name ctx.current_comptime_params ->
                  found := true
              | _ -> ());
              walk_desc e.edesc
            and walk_desc = function
              | Ast.Expr_binary (_, a, b) ->
                  walk_expr a;
                  walk_expr b
              | Ast.Expr_unary (_, a) -> walk_expr a
              | Ast.Expr_call (callee, args) ->
                  walk_expr callee;
                  List.iter (fun (a : Ast.arg) -> walk_expr a.arg_expr) args
              | Ast.Expr_block blk | Ast.Expr_comptime blk | Ast.Expr_unsafe blk
                ->
                  walk_block blk
              | Ast.Expr_if ife -> (
                  walk_expr ife.if_cond;
                  walk_block ife.if_then;
                  match ife.if_else with
                  | Some (Ast.Else_block b) -> walk_block b
                  | Some (Ast.Else_if e) -> walk_expr e
                  | None -> ())
              | Ast.Expr_list elems -> List.iter walk_expr elems
              | Ast.Expr_field (base, _) -> walk_expr base
              | Ast.Expr_index (base, index) ->
                  walk_expr base;
                  walk_expr index
              | _ -> ()
            and walk_block (blk : Ast.block) =
              List.iter
                (fun (s : Ast.stmt) ->
                  match s.sdesc with
                  | Ast.Stmt_expr e -> walk_expr e
                  | Ast.Stmt_decl
                      {
                        Ast.idesc = Ast.Item_binding { binit = Some init; _ };
                        _;
                      } ->
                      walk_expr init
                  | Ast.Stmt_assign (_, _, e) -> walk_expr e
                  | Ast.Stmt_return (Some e) -> walk_expr e
                  | _ -> ())
                blk.bstmts
            in
            walk_block block;
            !found
          in
          if not references_comptime_param then
            error ctx "E0318" span
              "comptime block is not compile-time evaluable (D-MET-1): runtime \
               values, mutable state, and extern calls cannot appear in \
               comptime";
          mk hb.Hir.bty (Hir.Expr_comptime hb) span)
  | Ast.Expr_asm (lit, operands) ->
      if ctx.unsafe_depth = 0 then
        error ctx "E0400" span "asm requires an unsafe block (D-SAF-12)";
      let template =
        Option.value
          (Typeck_fmt.decode_string_literal lit.ltext)
          ~default:lit.ltext
      in
      let hops =
        List.concat_map
          (fun (x, id) ->
            let role = id.Ast.name in
            if not (List.mem role [ "inputs"; "outputs"; "clobbers" ]) then
              error ctx "E0318" span
                ("unknown asm operand role `" ^ role
               ^ "` (inputs, outputs, or clobbers, D-SYS-2)");
            match x.Ast.edesc with
            | Ast.Expr_list elems ->
                List.map
                  (fun e -> (check checker ctx env ~expected:None e, role))
                  elems
            | _ -> [ (check checker ctx env ~expected:None x, role) ])
          operands
      in
      mk
        (Option.value expected ~default:Hir.Ty_void)
        (Hir.Expr_asm (template, hops))
        span
  | Ast.Expr_unreachable -> mk Hir.Ty_never Hir.Expr_unreachable span
  | Ast.Expr_invalid -> invalid span

and hir_of_comptime_value ~expected ty value span =
  let rec go ty value =
    match (ty, value) with
    | _, Typeck_comptime.VInt n ->
        let t = match ty with Hir.Ty_int _ -> ty | _ -> Hir.Ty_int Hir.I32 in
        Some (mk t (Hir.Expr_literal (Hir.Lit_int, Int64.to_string n)) span)
    | _, Typeck_comptime.VBool b ->
        Some
          (mk Hir.Ty_bool
             (Hir.Expr_literal (Hir.Lit_bool, string_of_bool b))
             span)
    | _, Typeck_comptime.VFloat f ->
        let t = match ty with Hir.Ty_float _ -> ty | _ -> Hir.Ty_float 64 in
        Some
          (mk t
             (Hir.Expr_literal (Hir.Lit_float, Printf.sprintf "%.17g" f))
             span)
    | _, Typeck_comptime.VStr str ->
        Some
          (mk Hir.Ty_str
             (Hir.Expr_literal (Hir.Lit_string, Printf.sprintf "%S" str))
             span)
    | Hir.Ty_array (n, elem), Typeck_comptime.VArray elems ->
        let helems = List.map (fun v -> go elem v) elems in
        if List.exists Option.is_none helems then None
        else
          Some
            (mk
               (Hir.Ty_array (n, elem))
               (Hir.Expr_list (List.filter_map Fun.id helems))
               span)
    | Hir.Ty_slice (elem, const_), Typeck_comptime.VArray elems ->
        let helems = List.map (fun v -> go elem v) elems in
        if List.exists Option.is_none helems then None
        else
          Some
            (mk
               (Hir.Ty_slice (elem, const_))
               (Hir.Expr_list (List.filter_map Fun.id helems))
               span)
    | Hir.Ty_tuple tys, Typeck_comptime.VArray elems
      when List.length tys = List.length elems ->
        let helems = List.map2 go tys elems in
        if List.exists Option.is_none helems then None
        else Some (mk ty (Hir.Expr_list (List.filter_map Fun.id helems)) span)
    | _, Typeck_comptime.VRecord (name, fields) ->
        let hfields =
          List.map
            (fun (fname, v) ->
              Option.map (fun e -> (fname, e)) (go Hir.Ty_invalid v))
            fields
        in
        if List.exists Option.is_none hfields then None
        else
          Some
            (mk ty
               (Hir.Expr_record
                  ( Option.map (String.split_on_char '.') name,
                    List.filter_map Fun.id hfields ))
               span)
    | _, Typeck_comptime.VArray elems ->
        let helems = List.map (fun v -> go Hir.Ty_invalid v) elems in
        if List.exists Option.is_none helems then None
        else
          let helems = List.filter_map Fun.id helems in
          let elem_ty =
            match helems with e :: _ -> e.Hir.ety | [] -> Hir.Ty_invalid
          in
          Some
            (mk
               (Hir.Ty_array (Some (List.length helems), elem_ty))
               (Hir.Expr_list helems) span)
  in
  ignore expected;
  go ty value

and check_literal ctx ~expected (lit : Ast.literal) span =
  let kind = literal_kind lit.lkind in
  let ty =
    match lit.lkind with
    | Ast.Lit_int -> (
        match expected with
        | Some (Hir.Ty_union members)
          when List.exists
                 (function Hir.Ty_literal t -> t = lit.ltext | _ -> false)
                 members ->
            Hir.Ty_literal lit.ltext
        | Some (Hir.Ty_literal t) when t = lit.ltext -> Hir.Ty_literal t
        | Some (Hir.Ty_int width) ->
            if not (T.int_literal_fits lit.ltext width) then
              error ctx "E0306" span
                ("integer literal " ^ lit.ltext ^ " does not fit in "
                ^ Hir_pp.ty_to_string (Hir.Ty_int width));
            Hir.Ty_int width
        | Some (Hir.Ty_float _) ->
            error ctx "E0300" span
              "integer literal where a float is expected; no implicit \
               int-to-float conversion (D-TYP-2)";
            Hir.Ty_int Hir.I32
        | _ -> Hir.Ty_int Hir.I32)
    | Ast.Lit_float -> (
        match expected with
        | Some (Hir.Ty_float 32) -> Hir.Ty_float 32
        | Some (Hir.Ty_int _) ->
            error ctx "E0300" span
              "float literal where an integer is expected; no implicit \
               float-to-int conversion (D-TYP-2)";
            Hir.Ty_float 64
        | _ -> Hir.Ty_float 64)
    | Ast.Lit_string | Ast.Lit_raw_string | Ast.Lit_fenced_string -> (
        match expected with
        | Some (Hir.Ty_union members)
          when List.exists
                 (function Hir.Ty_literal t -> t = lit.ltext | _ -> false)
                 members ->
            Hir.Ty_literal lit.ltext
        | Some (Hir.Ty_literal t) when t = lit.ltext -> Hir.Ty_literal t
        | Some (Hir.Ty_sentinel_pointer (_, Hir.Ty_int Hir.U8) as t) -> t
        | Some (Hir.Ty_many_pointer (Hir.Ty_int Hir.U8) as t) -> t
        | _ -> Hir.Ty_str)
    | Ast.Lit_char -> Hir.Ty_char
    | Ast.Lit_bool -> (
        match expected with
        | Some (Hir.Ty_union members)
          when List.exists
                 (function Hir.Ty_literal t -> t = lit.ltext | _ -> false)
                 members ->
            Hir.Ty_literal lit.ltext
        | Some (Hir.Ty_literal t) when t = lit.ltext -> Hir.Ty_literal t
        | _ -> Hir.Ty_bool)
  in
  mk ty (Hir.Expr_literal (kind, lit.ltext)) span
