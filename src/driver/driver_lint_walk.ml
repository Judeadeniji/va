open Va_base
module Ast = Va_syntax.Ast

(* Syntax lint walker. Syntax and scope only, conservative:
   anything that needs types, aliasing, or interprocedural facts to
   prove stays silent rather than risk a false positive. *)

open Driver_lint_state

let declare_pattern st kind pat =
  Driver_lint_scan.declare_pattern (fun id -> ignore (declare st kind id)) pat

let rec walk_ty st ty =
  Driver_lint_scan.walk_ty (mark_read st) (walk_expr st) ty

and walk_sig st sig_ =
  Driver_lint_scan.walk_sig (mark_read st) (walk_expr st) sig_

and check_condition st kind cond =
  Driver_lint_scan.check_condition (warn st) st.narrowed kind cond

and walk_expr st (e : Ast.expr) =
  Driver_lint_expr.check_binary_lints
    ~float_names:(names_with_ty st [ "f32"; "f64" ])
    ~int_names:
      (names_with_ty st
         [
           "i8";
           "i16";
           "i32";
           "i64";
           "u8";
           "u16";
           "u32";
           "u64";
           "isize";
           "usize";
         ])
    (warn st) e;
  (match e.edesc with
  | Ast.Expr_literal lit ->
      List.iter (mark_read st) (Driver_lint_scan.capture_names lit)
  | Ast.Expr_call ({ Ast.edesc = Ast.Expr_field (base, _); _ }, _) ->
      mark_root_write st base
  | Ast.Expr_unary (Ast.Addr, { Ast.edesc = Ast.Expr_name [ id ]; _ }) -> (
      match lookup st id.name with Some b -> b.baddr <- true | None -> ())
  | Ast.Expr_intrinsic (id, _) when id.name = "import" && st.fn_depth > 0 ->
      warn st "W0026" e.espan
        "this import is inside a function or block; move it to the top of the \
         file so the module's dependencies are visible in one place"
  | _ -> ());
  match e.edesc with
  | Ast.Expr_name (id :: _) ->
      note_site st "deprecated";
      mark_read st id.name
  | Ast.Expr_name [] -> ()
  | Ast.Expr_binary (_, a, b) ->
      walk_expr st a;
      walk_expr st b
  | Ast.Expr_unary (_, a) -> walk_expr st a
  | Ast.Expr_call (callee, args) ->
      (match callee.edesc with
      | Ast.Expr_name path ->
          let last = match List.rev path with id :: _ -> id.name | [] -> "" in
          if
            last <> ""
            && ((last.[0] >= 'A' && last.[0] <= 'Z')
               || List.mem last
                    [
                      "i8";
                      "i16";
                      "i32";
                      "i64";
                      "u8";
                      "u16";
                      "u32";
                      "u64";
                      "f32";
                      "f64";
                      "bool";
                      "char";
                      "str";
                    ])
          then note_site st "redundant_cast"
      | _ -> ());
      walk_expr st callee;
      List.iter (fun (a : Ast.arg) -> walk_expr st a.arg_expr) args
  | Ast.Expr_block blk | Ast.Expr_comptime blk ->
      with_scope st (fun () -> walk_block st blk)
  | Ast.Expr_unsafe blk ->
      let unsafe_fix =
        {
          Diagnostic.fix_title = "Remove unnecessary `unsafe`";
          fix_span = e.espan;
          fix_text = None;
          fix_from_span = Some blk.bspan;
        }
      in
      if st.unsafe_depth > 0 then
        warn st "W0025" e.espan ~fix:unsafe_fix
          "this `unsafe` block is already inside an `unsafe` block, so it adds \
           nothing; remove the inner one"
      else if
        Driver_lint_expr.unsafe_unnecessary ~mutable_globals:st.mutable_globals
          blk
      then
        warn st "W0025" e.espan ~fix:unsafe_fix
          "nothing in this `unsafe` block needs `unsafe`; remove it so the \
           genuinely unsafe code stands out";
      st.unsafe_depth <- st.unsafe_depth + 1;
      with_scope st (fun () -> walk_block st blk);
      st.unsafe_depth <- st.unsafe_depth - 1
  | Ast.Expr_if ife -> walk_if st ife
  | Ast.Expr_switch (scrut, arms) ->
      walk_expr st scrut;
      Driver_lint_expr.check_switch_arms (warn st) arms;
      List.iter
        (fun (arm : Ast.arm) ->
          with_scope st (fun () ->
              Option.iter (declare_pattern st "variable") arm.arm_pat;
              List.iter
                (fun id -> ignore (declare st "variable" id))
                arm.arm_payload;
              Option.iter (walk_expr st) arm.arm_guard;
              warn_empty st arm.arm_body "switch arm";
              walk_block st arm.arm_body))
        arms
  | Ast.Expr_while (label, cond, capture, body) ->
      ignore label;
      check_condition st "while" cond;
      walk_expr st cond;
      Driver_lint_expr.check_loop_progress (warn st) cond body;
      if
        Driver_lint_scan.constant_condition cond <> Some true
        && not (Driver_lint_scan.expr_has_call cond)
      then warn_empty st body "loop";
      st.loop_depth <- st.loop_depth + 1;
      with_scope st (fun () ->
          Option.iter (fun id -> ignore (declare st "variable" id)) capture;
          walk_block st body);
      st.loop_depth <- st.loop_depth - 1
  | Ast.Expr_closure (sig_, body) ->
      walk_sig st sig_;
      let saved_loop = st.loop_depth in
      let saved_void = st.fn_void in
      let saved_unsafe = st.unsafe_depth in
      st.loop_depth <- 0;
      st.fn_depth <- st.fn_depth + 1;
      st.unsafe_depth <- 0;
      st.fn_void <- ret_void_kind sig_.ret;
      with_scope st (fun () ->
          List.iter
            (fun (p : Ast.param) ->
              match p.pdesc with
              | Ast.Param_name id ->
                  ignore
                    (declare
                       ?ty:(Option.bind p.pty Driver_lint_expr.ty_simple_name)
                       st "parameter" id)
              | Ast.Param_pattern pat -> declare_pattern st "variable" pat
              | Ast.Param_variadic -> ())
            sig_.params;
          st.next_block_is_fn <- true;
          walk_block st body);
      st.loop_depth <- saved_loop;
      st.fn_void <- saved_void;
      st.fn_depth <- st.fn_depth - 1;
      st.unsafe_depth <- saved_unsafe
  | Ast.Expr_list elems -> List.iter (walk_expr st) elems
  | Ast.Expr_vec (lane_ty, elems) ->
      walk_ty st lane_ty;
      List.iter (walk_expr st) elems
  | Ast.Expr_record (path, fields) ->
      (match path with
      | Some (id :: _) -> mark_read st id.name
      | Some [] | None -> ());
      List.iter (fun (_, fe) -> walk_expr st fe) fields
  | Ast.Expr_field (base, _) -> walk_expr st base
  | Ast.Expr_index (base, index) ->
      walk_expr st base;
      walk_expr st index
  | Ast.Expr_slice (base, lo, hi, _) ->
      walk_expr st base;
      Option.iter (walk_expr st) lo;
      Option.iter (walk_expr st) hi
  | Ast.Expr_range (lo, hi, _) ->
      Option.iter (walk_expr st) lo;
      Option.iter (walk_expr st) hi
  | Ast.Expr_propagate a | Ast.Expr_unwrap_optional a -> walk_expr st a
  | Ast.Expr_tuple_index (base, _) -> walk_expr st base
  | Ast.Expr_intrinsic (_, args) -> List.iter (walk_expr st) args
  | Ast.Expr_type ty -> walk_ty st ty
  | Ast.Expr_asm (_, operands) ->
      List.iter (fun (oe, _) -> walk_expr st oe) operands
  | Ast.Expr_literal _ | Ast.Expr_dot_shorthand _ | Ast.Expr_null
  | Ast.Expr_unreachable | Ast.Expr_invalid ->
      ()

and walk_if st (ife : Ast.if_expr) =
  let as_stmt = st.stmt_if in
  st.stmt_if <- false;
  if not ife.if_comptime then check_condition st "if" ife.if_cond;
  warn_empty st ife.if_then "if";
  (* A compile-time conditional ([comptime if], [T == i32],
     [@size_of(T)] and friends) keeps its [else]: the else is the
     other instantiation or target, not dead code, and moving it
     after the [if] would typecheck it for every type. *)
  let comptime_cond =
    let rec go (e : Ast.expr) =
      match e.edesc with
      | Ast.Expr_intrinsic (id, args) ->
          List.mem id.name
            [
              "type_eq";
              "size_of";
              "align_of";
              "offset_of";
              "type_info";
              "is_zero_valid";
              "is_any_bits_valid";
            ]
          || List.exists go args
      | Ast.Expr_binary ((Ast.Eq | Ast.Not_eq), a, b) ->
          let type_shaped (x : Ast.expr) =
            match x.edesc with
            | Ast.Expr_type _ -> true
            | Ast.Expr_name path -> (
                match List.rev path with
                | last :: _ ->
                    String.length last.name > 0
                    && last.name.[0] >= 'A'
                    && last.name.[0] <= 'Z'
                    || List.mem last.name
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
                           "void";
                           "never";
                           "error";
                           "type";
                         ]
                | [] -> false)
            | Ast.Expr_field (_, field) ->
                String.length field.name > 0
                && field.name.[0] >= 'A'
                && field.name.[0] <= 'Z'
            | _ -> false
          in
          type_shaped a || type_shaped b || go a || go b
      | Ast.Expr_binary (_, a, b) -> go a || go b
      | Ast.Expr_unary (_, a) -> go a
      | _ -> false
    in
    ife.if_comptime || go ife.if_cond
  in
  (match ife.if_else with
  | Some (Ast.Else_block blk) ->
      warn_empty st blk "else";
      if
        as_stmt && (not comptime_cond)
        && Driver_lint_expr.block_diverges ife.if_then
      then
        warn st "W0020" blk.bspan
          "the branch above always leaves, so this `else` is not needed; move \
           its code after the `if` and drop the `else`"
  | Some (Ast.Else_if _) | None -> ());
  (match (ife.if_else, ife.if_capture, ife.if_then.bstmts) with
  | None, None, [ { Ast.sdesc = Ast.Stmt_expr inner; _ } ] -> (
      match inner.edesc with
      | Ast.Expr_if inner_if
        when inner_if.if_else = None && inner_if.if_capture = None
             && (not ife.if_comptime) && not inner_if.if_comptime ->
          warn st "W0021" inner.espan
            "this `if` only contains another `if`; combine the conditions with \
             `&&`"
      | _ -> ())
  | _ -> ());
  walk_expr st ife.if_cond;
  (match ife.if_else with
  | Some (Ast.Else_block else_blk)
    when List.length ife.if_then.bstmts >= 2
         && List.length else_blk.bstmts >= 2
         && Driver_lint_scan.block_text ife.if_then
            = Driver_lint_scan.block_text else_blk ->
      warn st "W0007" else_blk.bspan
        "both branches of this `if` do the same thing; remove the condition or \
         fix one branch"
  | Some (Ast.Else_block _) | Some (Ast.Else_if _) | None -> ());
  let narrowed = Driver_lint_scan.null_test ife.if_cond in
  (* Conditional top-level branches declare into module scope. *)
  let branch_scope f =
    if st.module_conditional then f () else with_scope st f
  in
  branch_scope (fun () ->
      Option.iter (fun id -> ignore (declare st "variable" id)) ife.if_capture;
      (match narrowed with
      | Some (name, is_not_null) ->
          st.narrowed <- (name, is_not_null) :: st.narrowed
      | None -> ());
      walk_block st ife.if_then);
  match ife.if_else with
  | Some (Ast.Else_block blk) ->
      branch_scope (fun () ->
          (match narrowed with
          | Some (name, is_not_null) ->
              st.narrowed <- (name, not is_not_null) :: st.narrowed
          | None -> ());
          walk_block st blk)
  | Some (Ast.Else_if e) -> walk_expr st e
  | None -> ()

and walk_block st (blk : Ast.block) =
  st.block_depth <- st.block_depth + 1;
  let is_fn = st.next_block_is_fn in
  st.next_block_is_fn <- false;
  let n = List.length blk.bstmts in
  List.iteri
    (fun i s ->
      st.cur_last <- i = n - 1;
      st.cur_fn_block <- is_fn;
      walk_stmt st s)
    blk.bstmts;
  st.block_depth <- st.block_depth - 1;
  Driver_lint_expr.check_dead_stores (warn st) blk

and walk_stmt st (s : Ast.stmt) =
  match s.sdesc with
  | Ast.Stmt_expr e ->
      if not st.cur_last then Driver_lint_expr.check_discarded (warn st) e;
      st.stmt_if <- true;
      walk_expr st e;
      st.stmt_if <- false
  | Ast.Stmt_decl item -> walk_item st item
  | Ast.Stmt_assign (target, op, e) ->
      (match (target, op, e.edesc) with
      | ( Ast.Target_expr { Ast.edesc = Ast.Expr_name [ id ]; _ },
          Ast.Assign,
          Ast.Expr_name [ rhs ] )
        when id.name = rhs.name ->
          warn st "W0009" s.sspan
            ~fix:
              {
                Diagnostic.fix_title = "Remove self-assignment";
                fix_span = s.sspan;
                fix_text = Some "";
                fix_from_span = None;
              }
            (Printf.sprintf
               "`%s = %s` assigns a variable to itself and does nothing" id.name
               id.name)
      | _ -> ());
      (match target with
      | Ast.Target_expr te -> (
          match te.edesc with
          | Ast.Expr_name [ id ] -> (
              if op <> Ast.Assign then mark_read st id.name;
              match lookup st id.name with
              | Some b -> b.bwrites <- b.bwrites + 1
              | None -> ())
          | _ ->
              mark_root_write st te;
              walk_expr st te)
      | Ast.Target_pattern pat ->
          let rec mark_pat (pat : Ast.pattern) =
            match pat.pat_desc with
            | Ast.Pat_name id -> (
                match lookup st id.name with
                | Some b -> b.bwrites <- b.bwrites + 1
                | None -> declare_pattern st "variable" pat)
            | Ast.Pat_tuple pats -> List.iter mark_pat pats
            | Ast.Pat_record (_, fields) ->
                List.iter
                  (fun (field, sub) ->
                    match sub with
                    | Some p -> mark_pat p
                    | None ->
                        mark_pat { pat with pat_desc = Ast.Pat_name field })
                  fields
            | _ -> ()
          in
          mark_pat pat);
      walk_expr st e
  | Ast.Stmt_return e ->
      note_site st "unreachable";
      if e = None && st.cur_last && st.cur_fn_block && st.fn_void <> Not_void
      then
        warn st "W0019" s.sspan
          ~fix:
            {
              Diagnostic.fix_title = "Remove needless `return`";
              fix_span = s.sspan;
              fix_text = Some "";
              fix_from_span = None;
            }
          (match st.fn_void with
          | Void_error_union ->
              "this `return` is the last statement of a function that returns \
               success or an error; falling off the end already returns \
               success, so it does nothing; remove it"
          | Pure_void | Not_void ->
              "this `return` is the last statement of a function that returns \
               nothing, so it does nothing; remove it");
      Option.iter (walk_expr st) e
  | Ast.Stmt_break (_, e) ->
      note_site st "unreachable";
      Option.iter (walk_expr st) e
  | Ast.Stmt_continue _ -> note_site st "unreachable"
  | Ast.Stmt_invalid -> ()
  | Ast.Stmt_defer e | Ast.Stmt_errdefer e ->
      if st.loop_depth > 0 then
        warn st "W0011" s.sspan
          "`defer` inside a loop registers one more deferred call on every \
           iteration, and they all run when the function returns; move it out \
           of the loop or use a block-scoped cleanup";
      walk_expr st e
  | Ast.Stmt_for (_, pat, iter, body) ->
      walk_expr st iter;
      warn_empty st body "loop";
      st.loop_depth <- st.loop_depth + 1;
      with_scope st (fun () ->
          declare_pattern st "variable" pat;
          walk_block st body);
      st.loop_depth <- st.loop_depth - 1

and walk_item st (item : Ast.item) =
  with_allow st item (fun () ->
      let check_pub vis span =
        if st.item_depth > 0 && vis <> Ast.Private then
          warn st "W0024" span
            "`pub` on a declaration inside a function does nothing, because \
             nothing outside the function can name it; remove `pub`"
      in
      match item.idesc with
      | Ast.Item_fn f ->
          if
            f.fowner = None && f.fvis = Ast.Pub_package
            && List.exists
                 (fun (param : Ast.param) ->
                   match param.pdesc with
                   | Ast.Param_name id -> id.name = "self"
                   | Ast.Param_pattern _ | Ast.Param_variadic -> false)
                 f.fsig.params
          then note_site st "legacy_method";
          check_pub f.fvis f.fname.nspan;
          walk_sig st f.fsig;
          Option.iter
            (fun body ->
              let saved_scopes = st.scopes in
              let saved_loop = st.loop_depth in
              let saved_void = st.fn_void in
              let saved_declare = st.declare_bindings in
              st.scopes <- [] :: saved_scopes;
              st.declare_bindings <- true;
              st.loop_depth <- 0;
              st.fn_depth <- st.fn_depth + 1;
              let saved_unsafe = st.unsafe_depth in
              st.unsafe_depth <- 0;
              st.fn_void <- ret_void_kind f.fsig.ret;
              List.iter
                (fun (p : Ast.param) ->
                  match p.pdesc with
                  | Ast.Param_name id ->
                      let b =
                        declare
                          ?ty:
                            (Option.bind p.pty Driver_lint_expr.ty_simple_name)
                          st "parameter" id
                      in
                      b.breads <- 1
                  | Ast.Param_pattern pat -> declare_pattern st "variable" pat
                  | Ast.Param_variadic -> ())
                f.fsig.params;
              st.item_depth <- st.item_depth + 1;
              st.next_block_is_fn <- true;
              walk_block st body;
              st.item_depth <- st.item_depth - 1;
              st.scopes <- saved_scopes;
              st.declare_bindings <- saved_declare;
              st.loop_depth <- saved_loop;
              st.fn_void <- saved_void;
              st.fn_depth <- st.fn_depth - 1;
              st.unsafe_depth <- saved_unsafe)
            f.fbody
      | Ast.Item_struct s ->
          check_pub s.svis s.sname.nspan;
          List.iter (fun (f : Ast.field) -> walk_ty st f.fty) s.sfields
      | Ast.Item_enum e ->
          check_pub e.evis e.ename.nspan;
          Option.iter (walk_ty st) e.ebacking;
          List.iter
            (fun (v : Ast.variant) ->
              List.iter (fun (f : Ast.field) -> walk_ty st f.fty) v.vpayload;
              Option.iter (walk_expr st) v.vdiscriminant)
            e.evariants
      | Ast.Item_type_alias a ->
          check_pub a.tvis a.tname.nspan;
          walk_ty st a.tty
      | Ast.Item_binding b -> (
          (match b.bpattern.pat_desc with
          | Ast.Pat_name id -> check_pub b.bvis id.nspan
          | _ -> ());
          Option.iter (walk_ty st) b.bty;
          (match (b.bty, b.binit) with
          | Some ty, Some init
            when Driver_lint_expr.redundant_annotation
                   ~ty_of_name:(ty_of_name st) ty init ->
              let fix =
                match b.bpattern.pat_desc with
                | Ast.Pat_name id ->
                    Some
                      {
                        Diagnostic.fix_title = "Remove redundant annotation";
                        fix_span =
                          { id.nspan with Span.end_off = ty.tspan.Span.end_off };
                        fix_text = None;
                        fix_from_span = Some id.nspan;
                      }
                | _ -> None
              in
              warn st "W0023" ty.tspan ?fix
                "this type annotation only repeats what the initializer \
                 already says; remove it"
          | _ -> ());
          Option.iter (walk_expr st) b.binit;
          if st.declare_bindings then
            match b.bpattern.pat_desc with
            | Ast.Pat_name id ->
                let binding =
                  declare ~is_var:(b.bkind = Ast.Bind_var)
                    ~has_init:(b.binit <> None)
                    ~exempt_unused:
                      (st.fn_depth = 0 && st.block_depth > 0
                      &&
                      match b.binit with
                      | Some { Ast.edesc = Ast.Expr_intrinsic (name, _); _ } ->
                          name.name = "import"
                      | _ -> false)
                    ?ty:(Option.bind b.bty Driver_lint_expr.ty_simple_name)
                    st "variable" id
                in
                if b.bkind = Ast.Bind_var then
                  binding.bkw_fix <-
                    Some
                      ( {
                          item.ispan with
                          Span.end_off = id.nspan.Span.start_off;
                        },
                        match b.bvis with
                        | Ast.Private -> "const "
                        | Ast.Pub -> "pub const "
                        | Ast.Pub_package -> "pub(package) const " )
            | _ -> declare_pattern st "variable" b.bpattern)
      | Ast.Item_test t ->
          if t.test_vis <> Ast.Private then
            warn st "W0024" item.ispan "`pub` on a test does nothing; remove it";
          let saved_scopes = st.scopes in
          let saved_void = st.fn_void in
          let saved_declare = st.declare_bindings in
          st.scopes <- [] :: saved_scopes;
          st.declare_bindings <- true;
          st.fn_void <- Pure_void;
          st.fn_depth <- st.fn_depth + 1;
          st.in_test <- st.in_test + 1;
          st.item_depth <- st.item_depth + 1;
          st.next_block_is_fn <- true;
          walk_block st t.test_body;
          st.in_test <- st.in_test - 1;
          st.item_depth <- st.item_depth - 1;
          st.scopes <- saved_scopes;
          st.declare_bindings <- saved_declare;
          st.fn_void <- saved_void;
          st.fn_depth <- st.fn_depth - 1
      | Ast.Item_comptime (_, e) ->
          (* Conditional top-level declarations (the [impl] import in
             a target [if]) live in module scope and are read from
             function bodies. *)
          let saved_declare = st.declare_bindings in
          let saved_conditional = st.module_conditional in
          st.declare_bindings <- true;
          st.module_conditional <- true;
          walk_expr st e;
          st.declare_bindings <- saved_declare;
          st.module_conditional <- saved_conditional
      | Ast.Item_invalid -> ())

let syntax_warnings config tracker (file : Ast.file) =
  let st = make_state config tracker in
  st.mutable_globals <-
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding b when b.bkind = Ast.Bind_var -> (
            match b.bpattern.pat_desc with
            | Ast.Pat_name id -> Some id.name
            | _ -> None)
        | _ -> None)
      file.fitems;
  List.iter (walk_item st) file.fitems;
  List.iter
    (fun b ->
      st.in_test <- (if b.bin_test then 1 else 0);
      st.active <- b.bactive;
      if
        b.breads = 0 && (not b.bexempt_unused)
        && (not (String.starts_with ~prefix:"_" b.bname))
        && b.bkind <> "parameter"
      then
        warn st "W0001" b.bspan
          (Printf.sprintf "unused %s `%s`" b.bkind b.bname);
      if
        b.bvar && b.bhas_init && b.bwrites = 0 && b.breads > 0 && (not b.baddr)
        && not (String.starts_with ~prefix:"_" b.bname)
      then
        warn st "W0022" b.bspan
          ?fix:
            (Option.map
               (fun (span, text) ->
                 {
                   Diagnostic.fix_title = "Change `var` to `const`";
                   fix_span = span;
                   fix_text = Some text;
                   fix_from_span = None;
                 })
               b.bkw_fix)
          (Printf.sprintf
             "`%s` is declared with `var` but never changed; use `const` so \
              readers know it stays put"
             b.bname))
    st.bindings;
  st.in_test <- 0;
  st.diags
