open Va_base
module H = Va_hir.Hir

(* Binding types read out of HIR: every name the typechecker
   resolved, the span that contains its name span, the rendered
   type, and the expression the type was inferred from. The
   dependency span is what partial analysis uses to suppress a type
   whose proof touched a neutralized region. *)

let render_hir_ty = Driver_lsp_render.render_hir_ty

(* One resolved binding: name, the span that contains its name span,
   and the rendered type. Matching picks the smallest containing
   span so shadowing and nested closures resolve to the inner
   binding. *)
type binding_ty = {
  bname : string;
  bspan : Span.t;
  bty : string;
  bdep : Span.t option;
      (* The expression the type was inferred from (initializer,
         iterable, condition, scrutinee), when there is one. *)
}

(* Everything editor type display reads out of one analysis of a
   file: binding and pattern types, function and closure return
   types, call argument parameter names, and member expression
   types, all rendered in source form. *)
type analysis = {
  bindings : binding_ty list;
  pattern_tys : (Span.t * string) list;
  fn_returns : (string * Span.t * string) list;
  arg_hints : (int * int * string) list;
      (** (argument start and end byte offsets, label) for call arguments whose
          parameter name is worth showing. *)
  closure_returns : (int * string) list;
      (** (body byte offset, rendered return type) for closures. *)
  member_tys : (Span.t * string) list;
      (** (expression span, rendered type) for tuple-index and index
          expressions, for member hover. *)
}

let binding_tys_of_hir (hir : H.module_) =
  let acc = ref [] in
  let pattern_tys = ref [] in
  let calls = ref [] in
  let closure_returns = ref [] in
  let member_tys = ref [] in
  let add ?dep name span ty =
    match render_hir_ty ty with
    | Some rendered ->
        acc :=
          { bname = name; bspan = span; bty = rendered; bdep = dep } :: !acc
    | None -> ()
  in
  let rec pattern ?dep (pat : H.pattern) =
    (match render_hir_ty pat.H.pty with
    | Some rendered ->
        pattern_tys := (pat.H.pspan, rendered, dep) :: !pattern_tys
    | None -> ());
    match pat.H.pdesc with
    | H.Pat_name name -> add ?dep name pat.H.pspan pat.H.pty
    | H.Pat_tuple pats -> List.iter (pattern ?dep) pats
    | H.Pat_record (_, fields) ->
        List.iter (fun (_, sub) -> pattern ?dep sub) fields
    | H.Pat_wildcard | H.Pat_literal _ | H.Pat_range _ | H.Pat_path _
    | H.Pat_type _ | H.Pat_invalid ->
        ()
  in
  let param (p : H.param) =
    (match p.H.pname with
    | Some name -> add name p.H.pspan p.H.pty
    | None -> ());
    Option.iter pattern p.H.ppattern
  in
  let payload_ty = function
    | H.Ty_optional inner -> Some inner
    | H.Ty_error_union (inner, _) -> Some inner
    | _ -> None
  in
  let rec expr (e : H.expr) =
    (match e.H.edesc with
    | H.Expr_tuple_index _ | H.Expr_index _ | H.Expr_slice _ -> (
        match render_hir_ty e.H.ety with
        | Some rendered -> member_tys := (e.H.espan, rendered) :: !member_tys
        | None -> ())
    | _ -> ());
    match e.H.edesc with
    | H.Expr_literal _ | H.Expr_null | H.Expr_name _ | H.Expr_dot_shorthand _
    | H.Expr_type _ | H.Expr_unreachable | H.Expr_invalid ->
        ()
    | H.Expr_unary (_, inner)
    | H.Expr_propagate inner
    | H.Expr_unwrap_optional inner ->
        expr inner
    | H.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | H.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | H.Expr_call (kind, callee, args) ->
        calls := (kind, callee, args) :: !calls;
        expr callee;
        List.iter (fun (arg : H.arg) -> expr arg.H.aexpr) args
    | H.Expr_field (inner, _) | H.Expr_tuple_index (inner, _) -> expr inner
    | H.Expr_index (a, b) ->
        expr a;
        expr b
    | H.Expr_slice (a, lo, hi, _) ->
        expr a;
        Option.iter expr lo;
        Option.iter expr hi
    | H.Expr_list elems -> List.iter expr elems
    | H.Expr_record (_, fields) -> List.iter (fun (_, v) -> expr v) fields
    | H.Expr_block block | H.Expr_unsafe block | H.Expr_comptime block ->
        block_ block
    | H.Expr_if (cond, capture, then_block, else_branch, _) -> (
        expr cond;
        (match (capture, payload_ty cond.H.ety) with
        | Some name, Some ty -> add ~dep:cond.H.espan name e.H.espan ty
        | _ -> ());
        block_ then_block;
        match else_branch with
        | None -> ()
        | Some (H.Else_block block) -> block_ block
        | Some (H.Else_if inner) -> expr inner)
    | H.Expr_switch (scrutinee, arms) ->
        expr scrutinee;
        List.iter
          (fun (arm : H.arm) ->
            Option.iter (pattern ~dep:scrutinee.H.espan) arm.H.apat;
            List.iter
              (fun (_, name, ty) ->
                (* A union switch payload ([case i32 => |ok|]) carries
                   no payload type of its own in HIR; the case pattern
                   type is the bound type. *)
                let ty =
                  match (render_hir_ty ty, arm.H.apat) with
                  | None, Some pat -> pat.H.pty
                  | _ -> ty
                in
                add ~dep:scrutinee.H.espan name arm.H.aspan ty)
              arm.H.apayload;
            Option.iter expr arm.H.aguard;
            block_ arm.H.abody)
          arms
    | H.Expr_while (_, cond, capture, body) ->
        expr cond;
        (match (capture, payload_ty cond.H.ety) with
        | Some name, Some ty -> add ~dep:cond.H.espan name e.H.espan ty
        | _ -> ());
        block_ body
    | H.Expr_closure (fn, captures, _alloc_captures, body) ->
        (match render_hir_ty fn.H.ret with
        | Some rendered ->
            closure_returns := (body.H.bspan, rendered) :: !closure_returns
        | None -> ());
        List.iter
          (fun (name, ty, _) ->
            Option.iter (fun name -> add name e.H.espan ty) name)
          fn.H.params;
        List.iter (fun (name, ty, _) -> add name e.H.espan ty) captures;
        block_ body
    | H.Expr_intrinsic (_, _, _, args) -> List.iter expr args
    | H.Expr_asm (_, operands) -> List.iter (fun (v, _) -> expr v) operands
  and block_ (block : H.block) = List.iter stmt block.H.bstmts
  and stmt (stmt : H.stmt) =
    match stmt.H.sdesc with
    | H.Stmt_decl item -> item_ item
    | H.Stmt_expr e | H.Stmt_defer e | H.Stmt_errdefer e -> expr e
    | H.Stmt_assign (target, _, value) ->
        (match target with
        | H.Target_expr e -> expr e
        | H.Target_pattern pat -> pattern pat);
        expr value
    | H.Stmt_return e | H.Stmt_break (_, e) -> Option.iter expr e
    | H.Stmt_continue _ | H.Stmt_invalid -> ()
    | H.Stmt_for (_, pat, iterable, body) ->
        pattern ~dep:iterable.H.espan pat;
        expr iterable;
        block_ body
  and item_ (item : H.item) =
    match item.H.idesc with
    | H.Item_fn { fparams; fbody; _ } ->
        List.iter param fparams;
        Option.iter block_ fbody
    | H.Item_binding { bpattern; binit; _ } ->
        let dep = Option.map (fun (init : H.expr) -> init.H.espan) binit in
        (match (bpattern.H.pdesc, binit) with
        | H.Pat_name name, Some init when render_hir_ty init.H.ety <> None -> (
            (* The initializer type is the declared type. The pattern
               type can be lossy: a tuple member that is optional or
               an error union is unwrapped in the pattern type, so
               [const ot = opt_pair()] would read [[i32, str]] for a
               [[?i32, str]] return. *)
            add ?dep name bpattern.H.pspan init.H.ety;
            match render_hir_ty bpattern.H.pty with
            | Some rendered ->
                pattern_tys := (bpattern.H.pspan, rendered, dep) :: !pattern_tys
            | None -> ())
        | _ -> pattern ?dep bpattern);
        Option.iter expr binit
    | H.Item_test { test_body; _ } -> block_ test_body
    | H.Item_struct _ | H.Item_enum _ | H.Item_type_alias _ | H.Item_pruned
    | H.Item_invalid ->
        ()
  in
  List.iter item_ hir.H.mitems;
  ( !acc,
    !pattern_tys,
    Driver_lsp_arg_hints.argument_hints_of_calls !calls,
    !closure_returns,
    !member_tys )

(* Return types of functions without a written return type, keyed by
   name and the item span containing the name span. *)
let fn_returns_of_hir (hir : H.module_) =
  List.filter_map
    (fun (item : H.item) ->
      match item.H.idesc with
      | H.Item_fn { fname; fret; fbody; _ } ->
          Option.map
            (fun rendered ->
              ( fname,
                item.H.ispan,
                rendered,
                Option.map (fun (body : H.block) -> body.H.bspan) fbody ))
            (render_hir_ty fret)
      | _ -> None)
    hir.H.mitems
