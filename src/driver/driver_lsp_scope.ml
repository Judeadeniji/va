open Va_base
module A = Va_syntax.Ast
open Driver_lsp_decls

(* See the .mli. Value and type names live in separate namespaces, so
   the walk carries two environments. An environment maps a name to the
   byte span of its binding, or [None] for a binding with no renameable
   span. Inner bindings shadow outer ones by standing earlier in the
   list; leaving a block drops everything the block added because the
   environment is threaded, never mutated. *)

type use = { uspan : int * int; ubinding : (int * int) option }
type env = (string * (int * int) option) list

let span_of (id : A.ident) = (id.nspan.Span.start_off, id.nspan.end_off)

let analyze target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let found_uses = ref [] in
  let shorthands = ref [] in
  let pattern_shorthands = ref [] in
  let record env (id : A.ident) =
    match List.assoc_opt id.name env with
    | Some binding ->
        found_uses := { uspan = span_of id; ubinding = binding } :: !found_uses
    | None -> ()
  in
  let bind env (id : A.ident) = (id.name, Some (span_of id)) :: env in
  let fmt_aliases =
    import_bindings target text
    |> List.filter_map (fun (alias, literal, _) ->
        if literal = "fmt" then Some alias else None)
  in
  let rec ty (venv, tenv) (t : A.ty) =
    match t.tdesc with
    | A.Ty_name ids | A.Ty_applied (ids, _) -> (
        path_use (venv, tenv) ids;
        match t.tdesc with
        | A.Ty_applied (_, args) -> List.iter (ty (venv, tenv)) args
        | A.Ty_name _ | A.Ty_error | A.Ty_optional _ | A.Ty_pointer _
        | A.Ty_many_pointer _ | A.Ty_sentinel_pointer _ | A.Ty_slice _
        | A.Ty_array _ | A.Ty_tuple _ | A.Ty_record _ | A.Ty_fn _ | A.Ty_union _
        | A.Ty_literal _ | A.Ty_null | A.Ty_invalid ->
            ())
    | A.Ty_error | A.Ty_literal _ | A.Ty_null | A.Ty_invalid -> ()
    | A.Ty_optional inner
    | A.Ty_pointer inner
    | A.Ty_many_pointer inner
    | A.Ty_slice (_, inner) ->
        ty (venv, tenv) inner
    | A.Ty_sentinel_pointer (sentinel, inner) ->
        Option.iter (expr (venv, tenv)) sentinel;
        ty (venv, tenv) inner
    | A.Ty_array (length, inner) ->
        expr (venv, tenv) length;
        ty (venv, tenv) inner
    | A.Ty_tuple members | A.Ty_union members ->
        List.iter (ty (venv, tenv)) members
    | A.Ty_record fields ->
        List.iter (fun (f : A.field) -> ty (venv, tenv) f.fty) fields
    | A.Ty_fn sig_ ->
        let env' = sig_env (venv, tenv) sig_ in
        Option.iter (ty env') sig_.ret
  and path_use (venv, tenv) = function
    | [] -> ()
    | [ id ] -> record tenv id
    | head :: _ -> record venv head
  and sig_env (venv, tenv) (sig_ : A.fn_sig) =
    (* Parameters enter scope in order: a type parameter is visible to
       the parameters after it. The capture name is a use of the outer
       binding and a fresh binding inside the body. *)
    let venv =
      match sig_.capture with
      | Some id ->
          record venv id;
          bind venv id
      | None -> venv
    in
    List.fold_left
      (fun (venv, tenv) (param : A.param) ->
        Option.iter (ty (venv, tenv)) param.pty;
        match param.pdesc with
        | A.Param_name id ->
            let is_type_param =
              match param.pty with
              | Some { A.tdesc = A.Ty_name [ t ]; _ } -> t.name = "type"
              | _ -> false
            in
            if is_type_param then (bind venv id, bind tenv id)
            else (bind venv id, tenv)
        | A.Param_pattern pat -> (pattern_bind (venv, tenv) pat, tenv)
        | A.Param_variadic -> (venv, tenv))
      (venv, tenv) sig_.params
  and pattern_bind (venv, tenv) (pat : A.pattern) =
    match pat.pat_desc with
    | A.Pat_wildcard | A.Pat_literal _ | A.Pat_invalid -> venv
    | A.Pat_name id -> bind venv id
    | A.Pat_tuple pats ->
        List.fold_left (fun venv pat -> pattern_bind (venv, tenv) pat) venv pats
    | A.Pat_record (ids, fields) ->
        path_use (venv, tenv) ids;
        List.fold_left
          (fun venv ((field : A.ident), sub) ->
            match sub with
            | None ->
                shorthands := span_of field :: !shorthands;
                pattern_shorthands :=
                  ( span_of field,
                    List.map (fun (i : A.ident) -> i.name) ids,
                    field.name )
                  :: !pattern_shorthands;
                bind venv field
            | Some sub -> pattern_bind (venv, tenv) sub)
          venv fields
    | A.Pat_range (lo, hi, _) ->
        expr (venv, tenv) lo;
        expr (venv, tenv) hi;
        venv
    | A.Pat_path ids ->
        path_use (venv, tenv) ids;
        venv
    | A.Pat_type t ->
        ty (venv, tenv) t;
        venv
  and pattern_assign (venv, tenv) (pat : A.pattern) =
    match pat.pat_desc with
    | A.Pat_wildcard | A.Pat_literal _ | A.Pat_invalid -> ()
    | A.Pat_name id -> record venv id
    | A.Pat_tuple pats -> List.iter (pattern_assign (venv, tenv)) pats
    | A.Pat_record (ids, fields) ->
        path_use (venv, tenv) ids;
        List.iter
          (fun ((field : A.ident), sub) ->
            match sub with
            | None ->
                shorthands := span_of field :: !shorthands;
                pattern_shorthands :=
                  ( span_of field,
                    List.map (fun (i : A.ident) -> i.name) ids,
                    field.name )
                  :: !pattern_shorthands;
                record venv field
            | Some sub -> pattern_assign (venv, tenv) sub)
          fields
    | A.Pat_range (lo, hi, _) ->
        expr (venv, tenv) lo;
        expr (venv, tenv) hi
    | A.Pat_path ids -> path_use (venv, tenv) ids
    | A.Pat_type t -> ty (venv, tenv) t
  and placeholders (venv, _tenv) (lit : A.literal) =
    (* Named placeholders in a fmt template: [{name}] or [{name:spec}].
       Scan the raw lexeme so spans land on the name inside the string.
       Escapes and doubled braces never start a placeholder. *)
    let raw = lit.ltext in
    let n = String.length raw in
    let base = lit.lspan.Span.start_off in
    let is_start c =
      (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_'
    in
    let is_char c = is_start c || (c >= '0' && c <= '9') in
    let rec go i =
      if i < n - 1 then
        if raw.[i] = '\\' then go (i + 2)
        else if raw.[i] = '{' && raw.[i + 1] = '{' then go (i + 2)
        else if raw.[i] = '}' && raw.[i + 1] = '}' then go (i + 2)
        else if raw.[i] = '{' && is_start raw.[i + 1] then (
          let stop = ref (i + 2) in
          while !stop < n && is_char raw.[!stop] do
            incr stop
          done;
          if !stop < n && (raw.[!stop] = '}' || raw.[!stop] = ':') then (
            let name = String.sub raw (i + 1) (!stop - i - 1) in
            (match List.assoc_opt name venv with
            | Some binding ->
                found_uses :=
                  { uspan = (base + i + 1, base + !stop); ubinding = binding }
                  :: !found_uses
            | None -> ());
            go !stop)
          else go (i + 1))
        else go (i + 1)
    in
    go 1
  and fmt_template (venv, tenv) callee (args : A.arg list) =
    match chain_of_expr callee with
    | Some [ alias; member ]
      when List.mem alias fmt_aliases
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
                ] -> (
        let index =
          match member with
          | "write" | "writeln" | "buf_print" | "alloc_print" -> 1
          | _ -> 0
        in
        match List.nth_opt args index with
        | Some arg -> (
            match arg.arg_expr.edesc with
            | A.Expr_literal ({ A.lkind = A.Lit_string; _ } as lit) ->
                placeholders (venv, tenv) lit
            | _ -> ())
        | None -> ())
    | _ -> ()
  and expr (venv, tenv) (e : A.expr) =
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_dot_shorthand _
    | A.Expr_unreachable | A.Expr_invalid ->
        ()
    | A.Expr_name [ id ] -> record venv id
    | A.Expr_name (head :: _) -> record venv head
    | A.Expr_name [] -> ()
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner
    | A.Expr_field (inner, _)
    | A.Expr_tuple_index (inner, _) ->
        expr (venv, tenv) inner
    | A.Expr_binary (_, a, b) | A.Expr_index (a, b) ->
        expr (venv, tenv) a;
        expr (venv, tenv) b
    | A.Expr_range (a, b, _) ->
        Option.iter (expr (venv, tenv)) a;
        Option.iter (expr (venv, tenv)) b
    | A.Expr_call (callee, args) ->
        fmt_template (venv, tenv) callee args;
        expr (venv, tenv) callee;
        List.iter (fun (arg : A.arg) -> expr (venv, tenv) arg.arg_expr) args
    | A.Expr_slice (a, lo, hi, _) ->
        expr (venv, tenv) a;
        Option.iter (expr (venv, tenv)) lo;
        Option.iter (expr (venv, tenv)) hi
    | A.Expr_list elems -> List.iter (expr (venv, tenv)) elems
    | A.Expr_vec (lane_ty, elems) ->
        ty (venv, tenv) lane_ty;
        List.iter (expr (venv, tenv)) elems
    | A.Expr_record (ids, fields) ->
        Option.iter (path_use (venv, tenv)) ids;
        List.iter
          (fun ((field : A.ident), (value : A.expr)) ->
            (match value.edesc with
            | A.Expr_name [ id ] when span_of id = span_of field ->
                shorthands := span_of field :: !shorthands
            | _ -> ());
            expr (venv, tenv) value)
          fields
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_expr (venv, tenv) block
    | A.Expr_if if_ -> (
        expr (venv, tenv) if_.if_cond;
        let then_venv =
          match if_.if_capture with Some id -> bind venv id | None -> venv
        in
        block_expr (then_venv, tenv) if_.if_then;
        match if_.if_else with
        | None -> ()
        | Some (A.Else_block block) -> block_expr (venv, tenv) block
        | Some (A.Else_if inner) -> expr (venv, tenv) inner)
    | A.Expr_switch (scrutinee, arms) ->
        expr (venv, tenv) scrutinee;
        List.iter
          (fun (arm : A.arm) ->
            let venv =
              match arm.arm_pat with
              | Some pat -> pattern_bind (venv, tenv) pat
              | None -> venv
            in
            let venv = List.fold_left bind venv arm.arm_payload in
            Option.iter (expr (venv, tenv)) arm.arm_guard;
            block_expr (venv, tenv) arm.arm_body)
          arms
    | A.Expr_while (_, cond, capture, body) ->
        expr (venv, tenv) cond;
        let venv =
          match capture with Some id -> bind venv id | None -> venv
        in
        block_expr (venv, tenv) body
    | A.Expr_closure (sig_, body) ->
        let env' = sig_env (venv, tenv) sig_ in
        Option.iter (ty env') sig_.ret;
        block_expr env' body
    | A.Expr_intrinsic (name, args) -> (
        match (name.name, args) with
        | "import", _ -> ()
        | "offset_of", [ ty_arg; _field ] -> expr (venv, tenv) ty_arg
        | _ -> List.iter (expr (venv, tenv)) args)
    | A.Expr_type t -> ty (venv, tenv) t
    | A.Expr_asm (_, operands) ->
        List.iter
          (fun (value, (id : A.ident)) ->
            expr (venv, tenv) value;
            record venv id)
          operands
  and block_expr (venv, tenv) (block : A.block) =
    ignore
      (List.fold_left
         (fun env stmt -> stmt_expr env stmt)
         (venv, tenv) block.bstmts)
  and stmt_expr (venv, tenv) (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> item_nested (venv, tenv) item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e ->
        expr (venv, tenv) e;
        (venv, tenv)
    | A.Stmt_assign (target, _, value) ->
        (match target with
        | A.Target_expr e -> expr (venv, tenv) e
        | A.Target_pattern pat -> pattern_assign (venv, tenv) pat);
        expr (venv, tenv) value;
        (venv, tenv)
    | A.Stmt_return e | A.Stmt_break (_, e) ->
        Option.iter (expr (venv, tenv)) e;
        (venv, tenv)
    | A.Stmt_continue _ | A.Stmt_invalid -> (venv, tenv)
    | A.Stmt_for (_, pat, iterable, body) ->
        expr (venv, tenv) iterable;
        let body_venv = pattern_bind (venv, tenv) pat in
        block_expr (body_venv, tenv) body;
        (venv, tenv)
  and binding (venv, tenv) (b : A.binding) =
    Option.iter (ty (venv, tenv)) b.bty;
    let names = pattern_names b.bpattern in
    let is_closure =
      match b.binit with
      | Some { A.edesc = A.Expr_closure _; _ } -> true
      | _ -> false
    in
    (* A binding is not in scope inside its own initializer, except a
       closure, which may call itself. *)
    let init_venv =
      if is_closure then List.fold_left bind venv names
      else
        (* Drop the binding itself (present in the top-level
           environment) so an outer name of the same spelling is what
           the initializer sees. *)
        List.fold_left
          (fun env (id : A.ident) ->
            let rec drop = function
              | [] -> []
              | (name, _) :: rest when name = id.name -> rest
              | entry :: rest -> entry :: drop rest
            in
            drop env)
          venv names
    in
    Option.iter (expr (init_venv, tenv)) b.binit;
    (* Pattern type paths are uses even though the names bind. *)
    ignore (pattern_bind (venv, tenv) b.bpattern);
    (List.fold_left bind venv names, tenv)
  and item_nested (venv, tenv) (item : A.item) =
    List.iter
      (fun (attr : A.attribute) ->
        List.iter (expr (venv, tenv)) attr.aargs;
        List.iter (fun (_, e) -> expr (venv, tenv) e) attr.anamed)
      item.iattrs;
    match item.idesc with
    | A.Item_fn f ->
        let venv = bind venv f.fname in
        (* An owner-qualified method spells its type parameters in
           the owner before declaring them: [fn List(T).get(T: type,
           ...)] uses the [T] the signature binds, so the owner is
           walked with those bindings already in scope. *)
        let binder_params =
          List.map
            (fun (id : A.ident) -> (id.name, Some (span_of id)))
            f.fowner_binders
        in
        let type_params =
          f.fsig.params
          |> List.filter_map (fun (param : A.param) ->
              match (param.pdesc, param.pty) with
              | A.Param_name id, Some { A.tdesc = A.Ty_name [ t ]; _ }
                when t.name = "type" ->
                  Some (id.name, Some (span_of id))
              | _ -> None)
        in
        Option.iter (ty (venv, binder_params @ type_params @ tenv)) f.fowner;
        let env' = sig_env (venv, tenv) f.fsig in
        Option.iter (ty env') f.fsig.ret;
        Option.iter (block_expr env') f.fbody;
        (venv, tenv)
    | A.Item_struct s ->
        let tenv = bind tenv s.sname in
        List.iter (fun (f : A.field) -> ty (venv, tenv) f.fty) s.sfields;
        (venv, tenv)
    | A.Item_enum e ->
        let venv = bind venv e.ename in
        let tenv = bind tenv e.ename in
        Option.iter (ty (venv, tenv)) e.ebacking;
        List.iter
          (fun (v : A.variant) ->
            List.iter (fun (f : A.field) -> ty (venv, tenv) f.fty) v.vpayload;
            Option.iter (expr (venv, tenv)) v.vdiscriminant)
          e.evariants;
        (venv, tenv)
    | A.Item_type_alias a ->
        let tenv = bind tenv a.tname in
        ty (venv, tenv) a.tty;
        (venv, tenv)
    | A.Item_binding b -> binding (venv, tenv) b
    | A.Item_test t ->
        block_expr (venv, tenv) t.test_body;
        (venv, tenv)
    | A.Item_comptime (_, e) ->
        expr (venv, tenv) e;
        (venv, tenv)
    | A.Item_invalid -> (venv, tenv)
  in
  (* Top-level names are visible throughout the file, in both
     namespaces according to their kind. *)
  let top = declarations target text in
  let venv, tenv =
    List.fold_left
      (fun (venv, tenv) decl ->
        let entry =
          (decl.dname, Some (decl.dspan.Span.start_off, decl.dspan.end_off))
        in
        match decl.dkind with
        | KFn -> (entry :: venv, entry :: tenv)
        | KStruct | KType -> (venv, entry :: tenv)
        | KEnum -> (entry :: venv, entry :: tenv)
        | KConst | KVar | KModule -> (entry :: venv, tenv)
        | KField | KVariant | KParam | KTest -> (venv, tenv))
      ([], []) top
  in
  List.iter
    (fun (item : A.item) ->
      match item.idesc with
      | A.Item_binding b ->
          (* Same initializer rule as a local binding, against the
             top-level environment. *)
          ignore (binding (venv, tenv) b)
      | A.Item_fn _ | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _
      | A.Item_test _ | A.Item_comptime _ | A.Item_invalid ->
          ignore (item_nested (venv, tenv) item))
    file.fitems;
  (List.rev !found_uses, List.rev !shorthands, List.rev !pattern_shorthands)

let uses target text =
  let found, _, _ = analyze target text in
  found

let record_shorthands target text =
  let _, shorthands, _ = analyze target text in
  shorthands

let pattern_shorthands target text =
  let _, _, patterns = analyze target text in
  patterns
