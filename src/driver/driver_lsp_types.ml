open Va_base
module H = Va_hir.Hir
module A = Va_syntax.Ast
open Driver_lsp_decls
open Driver_lsp_json

(* Inferred types from HIR. The diagnostics analysis already lowers
   the whole import graph the way [va check] does; this module reads
   binding types out of that HIR and renders them in source form.
   Nothing here guesses from initializer shapes: if typechecking did
   not produce a type, the editor shows nothing. *)

let render_hir_ty = Driver_lsp_render.render_hir_ty

(* One resolved binding: name, the span that contains its name span,
   and the rendered type. Matching picks the smallest containing
   span so shadowing and nested closures resolve to the inner
   binding. *)
type binding_ty = { bname : string; bspan : Span.t; bty : string }

let binding_tys_of_hir (hir : H.module_) =
  let acc = ref [] in
  let pattern_tys = ref [] in
  let calls = ref [] in
  let closure_returns = ref [] in
  let add name span ty =
    match render_hir_ty ty with
    | Some rendered ->
        acc := { bname = name; bspan = span; bty = rendered } :: !acc
    | None -> ()
  in
  let rec pattern (pat : H.pattern) =
    (match render_hir_ty pat.H.pty with
    | Some rendered -> pattern_tys := (pat.H.pspan, rendered) :: !pattern_tys
    | None -> ());
    match pat.H.pdesc with
    | H.Pat_name name -> add name pat.H.pspan pat.H.pty
    | H.Pat_tuple pats -> List.iter pattern pats
    | H.Pat_record (_, fields) -> List.iter (fun (_, sub) -> pattern sub) fields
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
    | H.Expr_if (cond, capture, then_block, else_branch) -> (
        expr cond;
        (match (capture, payload_ty cond.H.ety) with
        | Some name, Some ty -> add name e.H.espan ty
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
            Option.iter pattern arm.H.apat;
            List.iter
              (fun (name, _, ty) -> add name arm.H.aspan ty)
              arm.H.apayload;
            Option.iter expr arm.H.aguard;
            block_ arm.H.abody)
          arms
    | H.Expr_while (_, cond, capture, body) ->
        expr cond;
        (match (capture, payload_ty cond.H.ety) with
        | Some name, Some ty -> add name e.H.espan ty
        | _ -> ());
        block_ body
    | H.Expr_closure (fn, captures, _alloc_captures, body) ->
        (match render_hir_ty fn.H.ret with
        | Some rendered ->
            closure_returns :=
              (body.H.bspan.Span.start_off, rendered) :: !closure_returns
        | None -> ());
        List.iter
          (fun (name, ty, _) ->
            Option.iter (fun name -> add name e.H.espan ty) name)
          fn.H.params;
        List.iter (fun (name, ty) -> add name e.H.espan ty) captures;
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
        pattern pat;
        expr iterable;
        block_ body
  and item_ (item : H.item) =
    match item.H.idesc with
    | H.Item_fn { fparams; fbody; _ } ->
        List.iter param fparams;
        Option.iter block_ fbody
    | H.Item_binding { bpattern; binit; _ } ->
        pattern bpattern;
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
    !closure_returns )

(* Return types of functions without a written return type, keyed by
   name and the item span containing the name span. *)
let fn_returns_of_hir (hir : H.module_) =
  List.filter_map
    (fun (item : H.item) ->
      match item.H.idesc with
      | H.Item_fn { fname; fret; _ } ->
          Option.map
            (fun rendered -> (fname, item.H.ispan, rendered))
            (render_hir_ty fret)
      | _ -> None)
    hir.H.mitems

type analysis = {
  bindings : binding_ty list;
  pattern_tys : (Span.t * string) list;
  fn_returns : (string * Span.t * string) list;
  arg_hints : (int * int * string) list;
      (** (argument start and end byte offsets, label) for call arguments whose
          parameter name is worth showing. *)
  closure_returns : (int * string) list;
      (** (body byte offset, rendered return type) for closures. *)
}

(* Type-function instantiations lose their module in HIR naming
   ([List(i32)], not [collections.List(i32)]). Qualify with the
   import alias when exactly one imported module provides that type
   function and no local declaration shadows the name. *)
let qualify_rendered ~roots ~documents ~uri target text rendered =
  let own_names =
    List.map (fun decl -> decl.dname) (declarations ~uri target text)
  in
  let providers =
    import_bindings target text
    |> List.concat_map (fun (alias, _, _) ->
        Driver_lsp_resolve.module_members ~roots ~documents ~uri target text
          alias
        |> List.filter (fun decl ->
            decl.dchildren <> []
            || String.ends_with ~suffix:": type" decl.ddetail)
        |> List.map (fun decl -> (decl.dname, alias)))
  in
  let alias_of name =
    if List.mem name own_names then None
    else
      match
        List.filter_map
          (fun (provided, alias) ->
            if provided = name then Some alias else None)
          providers
        |> List.sort_uniq String.compare
      with
      | [ alias ] -> Some alias
      | _ -> None
  in
  let n = String.length rendered in
  let buffer = Buffer.create (n + 16) in
  let is_ident c =
    (c >= 'a' && c <= 'z')
    || (c >= 'A' && c <= 'Z')
    || (c >= '0' && c <= '9')
    || c = '_'
  in
  let rec go i prev =
    if i < n then
      if
        is_ident rendered.[i] && not (rendered.[i] >= '0' && rendered.[i] <= '9')
      then (
        let j = ref i in
        while !j < n && is_ident rendered.[!j] do
          incr j
        done;
        let name = String.sub rendered i (!j - i) in
        (match alias_of name with
        | Some alias when prev <> '.' && !j < n && rendered.[!j] = '(' ->
            Buffer.add_string buffer (alias ^ ".")
        | _ -> ());
        Buffer.add_string buffer name;
        go !j rendered.[!j - 1])
      else (
        Buffer.add_char buffer rendered.[i];
        go (i + 1) rendered.[i])
  in
  go 0 ' ';
  Buffer.contents buffer

let analysis_of ~cache ~roots ~documents ~uri target text =
  let _, _, hir =
    Driver_lsp_diag.analysis_of ~cache ~roots ~documents ~uri target text
  in
  match hir with
  | None ->
      {
        bindings = [];
        pattern_tys = [];
        fn_returns = [];
        arg_hints = [];
        closure_returns = [];
      }
  | Some hir ->
      let qualify = qualify_rendered ~roots ~documents ~uri target text in
      let bindings, pattern_tys, arg_hints, closure_returns =
        binding_tys_of_hir hir
      in
      {
        bindings =
          List.map
            (fun binding -> { binding with bty = qualify binding.bty })
            bindings;
        pattern_tys =
          List.map
            (fun (span, rendered) -> (span, qualify rendered))
            pattern_tys;
        fn_returns =
          List.map
            (fun (name, span, rendered) -> (name, span, qualify rendered))
            (fn_returns_of_hir hir);
        arg_hints;
        closure_returns =
          List.map
            (fun (offset, rendered) -> (offset, qualify rendered))
            closure_returns;
      }

let text_of_uri ~documents uri =
  match List.assoc_opt uri documents with
  | Some text -> Some text
  | None -> (
      try Some (In_channel.with_open_bin (path_of_uri uri) In_channel.input_all)
      with Sys_error _ -> None)

let contains outer inner =
  outer.Span.start_off <= inner.Span.start_off
  && inner.Span.end_off <= outer.Span.end_off

let smallest entries name span =
  entries
  |> List.filter (fun (entry_name, entry_span, _) ->
      entry_name = name && contains entry_span span)
  |> List.sort (fun (_, a, _) (_, b, _) ->
      compare
        (a.Span.end_off - a.Span.start_off)
        (b.Span.end_off - b.Span.start_off))
  |> function
  | (_, _, rendered) :: _ -> Some rendered
  | [] -> None

let binding_ty analysis name span =
  smallest
    (List.map (fun b -> (b.bname, b.bspan, b.bty)) analysis.bindings)
    name span

let enrich_detail decl rendered =
  match decl.dkind with
  | KFn ->
      if decl.dannotated then decl.ddetail else decl.ddetail ^ ": " ^ rendered
  | KVar | KConst | KParam -> (
      (* Replace a written annotation with the resolved type, so
         [const fixed: [size]i32] reads [const fixed: [3]i32], and
         append the type where none was written. A rest parameter is
         written [...xs: i32] but binds a slice, so its resolved type
         renders [[]const i32]; strip that slice wrapper to keep the
         declaration reading the way VA writes it. *)
      let rendered =
        if decl.dkind = KParam && String.starts_with ~prefix:"..." decl.ddetail
        then
          if String.starts_with ~prefix:"[]const " rendered then
            String.sub rendered 8 (String.length rendered - 8)
          else if String.starts_with ~prefix:"[]" rendered then
            String.sub rendered 2 (String.length rendered - 2)
          else rendered
        else rendered
      in
      match String.index_opt decl.ddetail ':' with
      | Some colon -> String.sub decl.ddetail 0 colon ^ ": " ^ rendered
      | None -> decl.ddetail ^ ": " ^ rendered)
  | KStruct | KEnum | KType | KField | KVariant | KModule | KTest ->
      decl.ddetail

let enrich_decls ~cache ~roots ~documents ~target decls =
  let by_uri = Hashtbl.create 8 in
  let analysis_for uri =
    match Hashtbl.find_opt by_uri uri with
    | Some analysis -> analysis
    | None ->
        let analysis =
          match text_of_uri ~documents uri with
          | Some text -> analysis_of ~cache ~roots ~documents ~uri target text
          | None ->
              {
                bindings = [];
                pattern_tys = [];
                fn_returns = [];
                arg_hints = [];
                closure_returns = [];
              }
        in
        Hashtbl.replace by_uri uri analysis;
        analysis
  in
  List.map
    (fun decl ->
      match decl.dkind with
      | (KVar | KConst | KParam) when decl.duri <> "" && not decl.dsynthetic
        -> (
          let analysis = analysis_for decl.duri in
          match binding_ty analysis decl.dname decl.dspan with
          | Some rendered -> { decl with ddetail = enrich_detail decl rendered }
          | None -> decl)
      | KFn when decl.duri <> "" && (not decl.dsynthetic) && not decl.dannotated
        -> (
          let analysis = analysis_for decl.duri in
          match smallest analysis.fn_returns decl.dname decl.dspan with
          | Some rendered -> { decl with ddetail = enrich_detail decl rendered }
          | None -> decl)
      | _ -> decl)
    decls

(* Type hint sites from the AST: unannotated bindings, for-loop
   variables, and parameter names with no written type of their own
   (in practice destructuring pattern parameters, since ordinary
   parameters require an annotation), plus the span of every written
   call argument. Types come from HIR; the argument spans keep hints
   for calls inside instantiated generic bodies, whose spans point
   into other files, from landing on this file by offset collision. *)
let hint_sites target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let acc = ref [] in
  let return_acc = ref [] in
  let arg_acc = ref [] in
  let add_pattern pat =
    List.iter
      (fun (id : A.ident) -> acc := (id.name, id.nspan) :: !acc)
      (pattern_names pat)
  in
  let add_params (sig_ : A.fn_sig) =
    List.iter
      (fun (param : A.param) ->
        match param.pdesc with
        | A.Param_name id ->
            if param.pty = None then acc := (id.name, id.nspan) :: !acc
        | A.Param_pattern pat -> add_pattern pat
        | A.Param_variadic -> ())
      sig_.params
  in
  let rec expr (e : A.expr) =
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        ()
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner ->
        expr inner
    | A.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | A.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | A.Expr_call (callee, args) ->
        expr callee;
        List.iter
          (fun (arg : A.arg) ->
            arg_acc :=
              (arg.arg_span.Span.start_off, arg.arg_span.Span.end_off)
              :: !arg_acc;
            expr arg.arg_expr)
          args
    | A.Expr_field (inner, _) | A.Expr_tuple_index (inner, _) -> expr inner
    | A.Expr_index (a, b) ->
        expr a;
        expr b
    | A.Expr_slice (a, lo, hi, _) ->
        expr a;
        Option.iter expr lo;
        Option.iter expr hi
    | A.Expr_list elems -> List.iter expr elems
    | A.Expr_record (_, fields) -> List.iter (fun (_, v) -> expr v) fields
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_ block
    | A.Expr_if if_ -> (
        expr if_.if_cond;
        Option.iter
          (fun (id : A.ident) -> acc := (id.name, id.nspan) :: !acc)
          if_.if_capture;
        block_ if_.if_then;
        match if_.if_else with
        | None -> ()
        | Some (A.Else_block block) -> block_ block
        | Some (A.Else_if inner) -> expr inner)
    | A.Expr_switch (scrutinee, arms) ->
        expr scrutinee;
        List.iter
          (fun (arm : A.arm) ->
            (* Payload bindings after the arrow and names the pattern
               binds are declarations with no written type, like a
               destructuring binding: [case Shape.Circle => |radius|]
               shows [radius: f64]. *)
            Option.iter add_pattern arm.arm_pat;
            List.iter
              (fun (id : A.ident) -> acc := (id.name, id.nspan) :: !acc)
              arm.arm_payload;
            Option.iter expr arm.arm_guard;
            block_ arm.arm_body)
          arms
    | A.Expr_while (_, cond, capture, body) ->
        expr cond;
        Option.iter
          (fun (id : A.ident) -> acc := (id.name, id.nspan) :: !acc)
          capture;
        block_ body
    | A.Expr_closure (sig_, body) ->
        add_params sig_;
        if sig_.ret = None then
          return_acc := (None, None, body.bspan) :: !return_acc;
        block_ body
    | A.Expr_intrinsic (_, args) -> List.iter expr args
    | A.Expr_asm (_, operands) -> List.iter (fun (v, _) -> expr v) operands
  and block_ (block : A.block) = List.iter stmt block.bstmts
  and stmt (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> item_ item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> expr e
    | A.Stmt_assign (_, _, value) -> expr value
    | A.Stmt_return e | A.Stmt_break (_, e) -> Option.iter expr e
    | A.Stmt_continue _ | A.Stmt_invalid -> ()
    | A.Stmt_for (_, pat, iterable, body) ->
        add_pattern pat;
        expr iterable;
        block_ body
  and item_ (item : A.item) =
    match item.idesc with
    | A.Item_fn fn ->
        add_params fn.fsig;
        (match (fn.fsig.ret, fn.fbody) with
        | None, Some body ->
            return_acc :=
              (Some fn.fname.name, Some fn.fname.nspan, body.bspan)
              :: !return_acc
        | _ -> ());
        Option.iter block_ fn.fbody
    | A.Item_binding binding ->
        if binding.bty = None && import_literal_of binding = None then
          add_pattern binding.bpattern;
        Option.iter expr binding.binit
    | A.Item_test test -> block_ test.test_body
    | A.Item_comptime (_, e) -> expr e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        ()
  in
  List.iter item_ file.fitems;
  (List.rev !acc, List.rev !return_acc, !arg_acc)

let inlay_hints ~cache ~roots ~documents ~uri ~target text ~range:(lo, hi) =
  let analysis = analysis_of ~cache ~roots ~documents ~uri target text in
  let hint offset label kind padding_right =
    let line, character = Driver_lsp_pos.position_of_offset text offset in
    JObj
      [
        ( "position",
          JObj
            [
              ("line", JNum (float_of_int line));
              ("character", JNum (float_of_int character));
            ] );
        ("label", JStr label);
        ("kind", JNum (float_of_int kind));
        ("paddingLeft", JBool false);
        ("paddingRight", JBool padding_right);
      ]
  in
  let sites, return_sites, arg_spans = hint_sites target text in
  let type_hints =
    sites
    |> List.filter (fun (_, span) ->
        lo <= span.Span.end_off && span.Span.end_off <= hi)
    |> List.filter_map (fun (name, span) ->
        match binding_ty analysis name span with
        | None -> None
        | Some rendered ->
            Some
              ( span.Span.end_off,
                hint span.Span.end_off (": " ^ rendered) 1 false ))
  in
  (* Return hints sit where the annotation would go, right after the
     closing paren. An inferred [void] gets no hint: it is the default
     reading of a function with no written return type, and marking
     every procedure would be noise. *)
  let return_hints =
    return_sites
    |> List.filter_map (fun (name, name_span, body_span) ->
        let rendered =
          match (name, name_span) with
          | Some name, Some span -> smallest analysis.fn_returns name span
          | _ ->
              List.assoc_opt body_span.Span.start_off analysis.closure_returns
        in
        match rendered with
        | None | Some "void" -> None
        | Some rendered ->
            let rec back i =
              if i > 0 && (text.[i - 1] = ' ' || text.[i - 1] = '\t') then
                back (i - 1)
              else i
            in
            let offset = back body_span.Span.start_off in
            if lo <= offset && offset <= hi then
              Some
                ( offset,
                  hint offset (": " ^ rendered) 1
                    (offset = body_span.Span.start_off) )
            else None)
  in
  let parameter_hints =
    analysis.arg_hints
    |> List.filter (fun (offset, end_off, _) ->
        lo <= offset && offset <= hi && List.mem (offset, end_off) arg_spans)
    |> List.map (fun (offset, _, label) -> (offset, hint offset label 2 true))
  in
  type_hints @ return_hints @ parameter_hints
  |> List.sort (fun (a, _) (b, _) -> compare a b)
  |> List.map snd

type resolved = {
  rbindings : (string * Span.t * string) list;
  rpatterns : (Span.t * string) list;
  rfn_returns : (string * Span.t * string) list;
  rclosure_returns : (int * string) list;
}

let resolved_types ~cache ~roots ~documents ~uri target text =
  let analysis = analysis_of ~cache ~roots ~documents ~uri target text in
  {
    rbindings = List.map (fun b -> (b.bname, b.bspan, b.bty)) analysis.bindings;
    rpatterns = analysis.pattern_tys;
    rfn_returns = analysis.fn_returns;
    rclosure_returns = analysis.closure_returns;
  }
