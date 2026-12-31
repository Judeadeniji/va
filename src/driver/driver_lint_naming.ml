open Va_base
module Ast = Va_syntax.Ast
module Family = Lint_family

let is_lower c = c >= 'a' && c <= 'z'
let is_upper c = c >= 'A' && c <= 'Z'
let is_digit c = c >= '0' && c <= '9'

let strip_underscores name =
  let i = ref 0 in
  while !i < String.length name && name.[!i] = '_' do
    incr i
  done;
  String.sub name !i (String.length name - !i)

let is_snake name =
  let n = strip_underscores name in
  n <> ""
  && is_lower n.[0]
  && String.for_all (fun c -> is_lower c || is_digit c || c = '_') n

let is_camel name =
  let n = strip_underscores name in
  n <> ""
  && is_upper n.[0]
  && String.for_all (fun c -> is_lower c || is_upper c || is_digit c) n

let is_screaming name =
  let n = strip_underscores name in
  n <> "" && String.exists is_upper n
  && String.for_all (fun c -> is_upper c || is_digit c || c = '_') n

type state = {
  config : Driver_lint_config.t;
  tracker : Driver_lint_allow.t;
  mutable diags : Diagnostic.t list;
  mutable active : Driver_lint_allow.record list;
}

let check st convention ok kind (id : Ast.ident) =
  if
    (not (String.starts_with ~prefix:"_" id.name))
    && (not (ok id.name))
    && not (Driver_lint_allow.suppresses st.tracker st.active "naming")
  then
    let level = Driver_lint_config.level_of st.config "naming" in
    let make =
      if level = Family.Warn then Diagnostic.warning else Diagnostic.error
    in
    st.diags <-
      make ~code:"W0027" ~span:id.nspan
        (Printf.sprintf "%s `%s` should be %s" kind id.name convention)
      :: st.diags

let snake st kind id = check st "snake_case" is_snake kind id
let camel st kind id = check st "CamelCase" is_camel kind id
let screaming st kind id = check st "SCREAMING_SNAKE_CASE" is_screaming kind id

let rec pattern_names (pat : Ast.pattern) =
  match pat.pat_desc with
  | Ast.Pat_name id -> [ id ]
  | Ast.Pat_tuple pats -> List.concat_map pattern_names pats
  | Ast.Pat_record (_, fields) ->
      List.concat_map
        (fun (field, sub) ->
          match sub with Some p -> pattern_names p | None -> [ field ])
        fields
  | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
  | Ast.Pat_type _ | Ast.Pat_invalid ->
      []

let last_name path =
  match List.rev path with id :: _ -> Some id.Ast.name | [] -> None

(* A const whose value is a type, a module, or a re-export keeps the
   name it aliases: [const List = list.List], [const Bytes =
   List(u8)], [const fmt = @import("fmt")]. *)
let const_exempt (b : Ast.binding) (id : Ast.ident) =
  match b.binit with
  | None -> false
  | Some init -> (
      match init.edesc with
      | Ast.Expr_intrinsic (name, _) -> name.name = "import"
      | Ast.Expr_name path -> last_name path = Some id.name || is_camel id.name
      | Ast.Expr_field (_, field) -> field.name = id.name || is_camel id.name
      | Ast.Expr_call (callee, _) -> (
          match callee.edesc with
          | Ast.Expr_name path ->
              is_camel id.name
              && Option.fold ~none:false ~some:is_camel (last_name path)
          | Ast.Expr_field (_, field) -> is_camel id.name && is_camel field.name
          | _ -> false)
      | Ast.Expr_type _ -> is_camel id.name
      | _ -> false)

let check_binding st (b : Ast.binding) =
  List.iter
    (fun id ->
      match b.bkind with
      | Ast.Bind_var -> snake st "variable" id
      | Ast.Bind_const | Ast.Bind_comptime_const ->
          if not (const_exempt b id) then screaming st "constant" id)
    (pattern_names b.bpattern)

let check_params st (sig_ : Ast.fn_sig) =
  List.iter
    (fun (p : Ast.param) ->
      match p.pdesc with
      | Ast.Param_name id ->
          let is_type_param =
            match p.pty with
            | Some { Ast.tdesc = Ast.Ty_name [ ty ]; _ } -> ty.name = "type"
            | _ -> false
          in
          if is_type_param then camel st "type parameter" id
          else snake st "parameter" id
      | Ast.Param_pattern pat ->
          List.iter (snake st "parameter") (pattern_names pat)
      | Ast.Param_variadic -> ())
    sig_.params

let is_type_fn (sig_ : Ast.fn_sig) =
  let is_type_ty (ty : Ast.ty) =
    match ty.tdesc with Ast.Ty_name [ id ] -> id.name = "type" | _ -> false
  in
  List.exists
    (fun (p : Ast.param) -> Option.fold ~none:false ~some:is_type_ty p.pty)
    sig_.params
  || Option.fold ~none:false ~some:is_type_ty sig_.ret

let rec walk_ty st (ty : Ast.ty) =
  match ty.tdesc with
  | Ast.Ty_record fields ->
      List.iter
        (fun (f : Ast.field) ->
          snake st "field" f.fname;
          walk_ty st f.fty)
        fields
  | Ast.Ty_optional t
  | Ast.Ty_pointer t
  | Ast.Ty_many_pointer t
  | Ast.Ty_slice (_, t)
  | Ast.Ty_sentinel_pointer (_, t) ->
      walk_ty st t
  | Ast.Ty_array (len, t) ->
      walk_expr st len;
      walk_ty st t
  | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.iter (walk_ty st) ts
  | Ast.Ty_fn sig_ -> walk_sig st sig_
  | Ast.Ty_applied (_, args) -> List.iter (walk_ty st) args
  | Ast.Ty_name _ | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null
  | Ast.Ty_invalid ->
      ()

and walk_sig st (sig_ : Ast.fn_sig) =
  List.iter (fun (p : Ast.param) -> Option.iter (walk_ty st) p.pty) sig_.params;
  Option.iter (walk_ty st) sig_.ret

and walk_block st (blk : Ast.block) = List.iter (walk_stmt st) blk.bstmts

and walk_stmt st (s : Ast.stmt) =
  match s.sdesc with
  | Ast.Stmt_decl item -> walk_item st item
  | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> walk_expr st e
  | Ast.Stmt_assign (target, _, e) ->
      (match target with
      | Ast.Target_pattern pat ->
          List.iter (snake st "variable") (pattern_names pat)
      | Ast.Target_expr te -> walk_expr st te);
      walk_expr st e
  | Ast.Stmt_return e | Ast.Stmt_break (_, e) -> Option.iter (walk_expr st) e
  | Ast.Stmt_for (_, pat, iter, body) ->
      List.iter (snake st "variable") (pattern_names pat);
      walk_expr st iter;
      walk_block st body
  | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()

and walk_expr st (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_block blk | Ast.Expr_unsafe blk | Ast.Expr_comptime blk ->
      walk_block st blk
  | Ast.Expr_if ife -> (
      walk_expr st ife.if_cond;
      Option.iter (snake st "variable") ife.if_capture;
      walk_block st ife.if_then;
      match ife.if_else with
      | Some (Ast.Else_block blk) -> walk_block st blk
      | Some (Ast.Else_if inner) -> walk_expr st inner
      | None -> ())
  | Ast.Expr_switch (scrut, arms) ->
      walk_expr st scrut;
      List.iter
        (fun (arm : Ast.arm) ->
          Option.iter
            (fun pat -> List.iter (snake st "variable") (pattern_names pat))
            arm.arm_pat;
          List.iter (snake st "variable") arm.arm_payload;
          Option.iter (walk_expr st) arm.arm_guard;
          walk_block st arm.arm_body)
        arms
  | Ast.Expr_while (_, cond, capture, body) ->
      walk_expr st cond;
      Option.iter (snake st "variable") capture;
      walk_block st body
  | Ast.Expr_closure (sig_, body) ->
      check_params st sig_;
      walk_sig st sig_;
      walk_block st body
  | Ast.Expr_binary (_, a, b) ->
      walk_expr st a;
      walk_expr st b
  | Ast.Expr_unary (_, a)
  | Ast.Expr_propagate a
  | Ast.Expr_unwrap_optional a
  | Ast.Expr_field (a, _)
  | Ast.Expr_tuple_index (a, _) ->
      walk_expr st a
  | Ast.Expr_call (callee, args) ->
      walk_expr st callee;
      List.iter (fun (a : Ast.arg) -> walk_expr st a.arg_expr) args
  | Ast.Expr_list elems -> List.iter (walk_expr st) elems
  | Ast.Expr_vec (lane_ty, elems) ->
      walk_ty st lane_ty;
      List.iter (walk_expr st) elems
  | Ast.Expr_record (_, fields) ->
      List.iter (fun (_, fe) -> walk_expr st fe) fields
  | Ast.Expr_index (a, b) ->
      walk_expr st a;
      walk_expr st b
  | Ast.Expr_slice (a, lo, hi, _) ->
      walk_expr st a;
      Option.iter (walk_expr st) lo;
      Option.iter (walk_expr st) hi
  | Ast.Expr_range (lo, hi, _) ->
      Option.iter (walk_expr st) lo;
      Option.iter (walk_expr st) hi
  | Ast.Expr_intrinsic (_, args) -> List.iter (walk_expr st) args
  | Ast.Expr_type ty -> walk_ty st ty
  | Ast.Expr_asm (_, operands) ->
      List.iter (fun (oe, _) -> walk_expr st oe) operands
  | Ast.Expr_literal _ | Ast.Expr_name _ | Ast.Expr_dot_shorthand _
  | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_invalid ->
      ()

and walk_item st (item : Ast.item) =
  let saved = st.active in
  st.active <- Driver_lint_allow.records_of_item st.tracker item @ st.active;
  (match item.idesc with
  | Ast.Item_fn f ->
      if f.fextern = None then (
        if is_type_fn f.fsig then camel st "type function" f.fname
        else snake st "function" f.fname;
        check_params st f.fsig);
      walk_sig st f.fsig;
      Option.iter (walk_block st) f.fbody
  | Ast.Item_struct s ->
      camel st "type" s.sname;
      let c_layout =
        List.exists
          (fun (attr : Ast.attribute) -> attr.aname.name = "c")
          item.iattrs
      in
      List.iter
        (fun (f : Ast.field) ->
          if not c_layout then snake st "field" f.fname;
          walk_ty st f.fty)
        s.sfields
  | Ast.Item_enum e ->
      camel st "type" e.ename;
      Option.iter (walk_ty st) e.ebacking;
      List.iter
        (fun (v : Ast.variant) ->
          camel st "variant" v.vname;
          List.iter
            (fun (f : Ast.field) ->
              snake st "field" f.fname;
              walk_ty st f.fty)
            v.vpayload;
          Option.iter (walk_expr st) v.vdiscriminant)
        e.evariants
  | Ast.Item_type_alias a ->
      camel st "type" a.tname;
      walk_ty st a.tty
  | Ast.Item_binding b ->
      check_binding st b;
      Option.iter (walk_ty st) b.bty;
      Option.iter (walk_expr st) b.binit
  | Ast.Item_test t -> walk_block st t.test_body
  | Ast.Item_comptime (_, e) -> walk_expr st e
  | Ast.Item_invalid -> ());
  st.active <- saved

let warnings config tracker (file : Ast.file) =
  if Driver_lint_config.level_of config "naming" = Family.Allow then []
  else
    let st = { config; tracker; diags = []; active = [] } in
    List.iter (walk_item st) file.fitems;
    List.sort
      (fun (a : Diagnostic.t) b ->
        compare a.span.Span.start_off b.span.Span.start_off)
      st.diags
