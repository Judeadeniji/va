open Va_base
module Ast = Va_syntax.Ast

(* Control-flow lint warnings. Syntax and scope only, conservative:
   anything that needs types, aliasing, or interprocedural facts to
   prove stays silent rather than risk a false positive. *)

type binding = {
  bname : string;
  bspan : Span.t;
  bkind : string;
  mutable breads : int;
  bactive : Driver_lint_allow.record list;
}

type state = {
  config : Driver_lint_config.t;
  tracker : Driver_lint_allow.t;
  mutable diags : Diagnostic.t list;
  mutable bindings : binding list;
  mutable scopes : (string * binding) list list;
  mutable narrowed : (string * bool) list;
  mutable loop_depth : int;
  mutable suppressed : string list;
  mutable declare_bindings : bool;
  mutable module_conditional : bool;
  mutable active : Driver_lint_allow.record list;
}

let warn st ?fix code span message =
  let family =
    match Lint_family.of_code code with
    | Some f -> f.Lint_family.fname
    | None -> Lint_family.group_name
  in
  let level = Driver_lint_config.level_of st.config family in
  if
    level <> Lint_family.Allow
    && not (Driver_lint_allow.suppresses st.tracker st.active family)
  then
    let make =
      if level = Lint_family.Warn then Diagnostic.warning else Diagnostic.error
    in
    st.diags <- make ~code ~span ?fix message :: st.diags

let lookup st name =
  let rec search = function
    | [] -> None
    | scope :: rest -> (
        match List.assoc_opt name scope with
        | Some b -> Some b
        | None -> search rest)
  in
  search st.scopes

let in_current_scope st name =
  match st.scopes with [] -> false | scope :: _ -> List.mem_assoc name scope

let declare st kind (id : Ast.ident) =
  let b =
    {
      bname = id.name;
      bspan = id.nspan;
      bkind = kind;
      breads = 0;
      bactive = st.active;
    }
  in
  let outer =
    match List.rev st.scopes with _module :: rest -> List.rev rest | [] -> []
  in
  let shadowed =
    List.exists (fun scope -> List.mem_assoc id.name scope) outer
    && not (in_current_scope st id.name)
  in
  if (not (String.starts_with ~prefix:"_" id.name)) && shadowed then
    warn st "W0006" id.nspan
      (Printf.sprintf
         "`%s` shadows an outer binding with the same name; rename one of them \
          so reads cannot be mistaken for the outer `%s`"
         id.name id.name);
  (match st.scopes with
  | scope :: rest -> st.scopes <- ((id.name, b) :: scope) :: rest
  | [] -> st.scopes <- [ [ (id.name, b) ] ]);
  st.bindings <- b :: st.bindings;
  b

let mark_read st name =
  (* Conditional top-level branches may declare the same name once per
     target; a read uses whichever alternative was selected. *)
  let rec search = function
    | [] -> ()
    | scope :: rest ->
        let hits = List.filter (fun (n, _) -> n = name) scope in
        if hits = [] then search rest
        else List.iter (fun (_, b) -> b.breads <- b.breads + 1) hits
  in
  search st.scopes

let with_scope st f =
  st.scopes <- [] :: st.scopes;
  let saved_narrowed = st.narrowed in
  f ();
  st.narrowed <- saved_narrowed;
  st.scopes <- (match st.scopes with _ :: rest -> rest | [] -> [])

let with_allow st item f =
  let saved = st.active in
  st.active <- Driver_lint_allow.records_of_item st.tracker item @ st.active;
  f ();
  st.active <- saved

(* Families whose diagnostics come from another pass (the
   typechecker, MIR flow): the allow that silences one is invisible
   here, so a plausible site marks it used rather than risk a false
   unused_allow warning. Conservative in the safe direction: it may
   miss a genuinely unused allow, never invent one. *)
let note_site st family =
  Driver_lint_allow.mark_used st.tracker st.active family

let rec declare_pattern st kind (pat : Ast.pattern) =
  match pat.pat_desc with
  | Ast.Pat_name id -> ignore (declare st kind id)
  | Ast.Pat_tuple pats -> List.iter (declare_pattern st kind) pats
  | Ast.Pat_record (_, fields) ->
      List.iter
        (fun (field, sub) ->
          match sub with
          | Some p -> declare_pattern st kind p
          | None -> ignore (declare st kind field))
        fields
  | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
  | Ast.Pat_type _ | Ast.Pat_invalid ->
      ()

let rec walk_ty st (ty : Ast.ty) =
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> mark_read st id.name
  | Ast.Ty_name _ -> ()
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
  | Ast.Ty_record fields ->
      List.iter (fun (f : Ast.field) -> walk_ty st f.fty) fields
  | Ast.Ty_fn sig_ -> walk_sig st sig_
  | Ast.Ty_applied ([ id ], args) ->
      mark_read st id.name;
      List.iter (walk_ty st) args
  | Ast.Ty_applied (_, args) -> List.iter (walk_ty st) args
  | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid -> ()

and walk_sig st (sig_ : Ast.fn_sig) =
  List.iter (fun (p : Ast.param) -> Option.iter (walk_ty st) p.pty) sig_.params;
  Option.iter (walk_ty st) sig_.ret

and check_condition st kind (cond : Ast.expr) =
  (match Driver_lint_scan.constant_condition cond with
  | Some value when not (kind = "while" && value) ->
      warn st "W0005" cond.espan
        (Printf.sprintf
           "this %s condition is always %s; remove the condition or fix it" kind
           (if value then "true" else "false"))
  | Some _ | None -> ());
  match Driver_lint_scan.null_test cond with
  | Some (name, is_not_null) -> (
      match List.assoc_opt name st.narrowed with
      | Some known when known = is_not_null ->
          warn st "W0005" cond.espan
            (Printf.sprintf
               "`%s` is already known to be %s here, so this check is redundant"
               name
               (if known then "non-null" else "null"))
      | Some _ ->
          warn st "W0005" cond.espan
            (Printf.sprintf
               "`%s` is already known to be %s here, so this check can never \
                hold"
               name
               (if is_not_null then "null" else "non-null"))
      | None -> ())
  | None -> ()

and walk_expr st (e : Ast.expr) =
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
  | Ast.Expr_block blk | Ast.Expr_unsafe blk | Ast.Expr_comptime blk ->
      with_scope st (fun () -> walk_block st blk)
  | Ast.Expr_if ife -> walk_if st ife
  | Ast.Expr_switch (scrut, arms) ->
      walk_expr st scrut;
      check_switch_arms st arms;
      List.iter
        (fun (arm : Ast.arm) ->
          with_scope st (fun () ->
              Option.iter (declare_pattern st "variable") arm.arm_pat;
              List.iter
                (fun id -> ignore (declare st "variable" id))
                arm.arm_payload;
              Option.iter (walk_expr st) arm.arm_guard;
              walk_block st arm.arm_body))
        arms
  | Ast.Expr_while (label, cond, capture, body) ->
      ignore label;
      check_condition st "while" cond;
      walk_expr st cond;
      check_loop_progress st cond body;
      st.loop_depth <- st.loop_depth + 1;
      with_scope st (fun () ->
          Option.iter (fun id -> ignore (declare st "variable" id)) capture;
          walk_block st body);
      st.loop_depth <- st.loop_depth - 1
  | Ast.Expr_closure (sig_, body) ->
      walk_sig st sig_;
      let saved_loop = st.loop_depth in
      st.loop_depth <- 0;
      with_scope st (fun () ->
          List.iter
            (fun (p : Ast.param) ->
              match p.pdesc with
              | Ast.Param_name id -> ignore (declare st "parameter" id)
              | Ast.Param_pattern pat -> declare_pattern st "variable" pat
              | Ast.Param_variadic -> ())
            sig_.params;
          walk_block st body);
      st.loop_depth <- saved_loop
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
  | Ast.Expr_literal lit ->
      List.iter (mark_read st) (Driver_lint_scan.capture_names lit)
  | Ast.Expr_dot_shorthand _ | Ast.Expr_null | Ast.Expr_unreachable
  | Ast.Expr_invalid ->
      ()

and walk_if st (ife : Ast.if_expr) =
  if not ife.if_comptime then check_condition st "if" ife.if_cond;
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

and check_switch_arms st arms =
  let seen = ref [] in
  List.iter
    (fun (arm : Ast.arm) ->
      (match arm.arm_pat with
      | Some pat when arm.arm_guard = None -> (
          match Driver_lint_scan.range_interval pat with
          | Some (lo, hi) ->
              if List.exists (fun (a, b) -> a <= lo && hi <= b) !seen then
                warn st "W0008" arm.arm_span
                  "this switch arm can never match: an earlier arm already \
                   covers every value it matches";
              seen := (lo, hi) :: !seen
          | None -> ())
      | Some _ | None -> ());
      if List.length arm.arm_body.bstmts >= 2 then
        List.iter
          (fun (other : Ast.arm) ->
            if
              other.arm_span <> arm.arm_span
              && List.length other.arm_body.bstmts >= 2
              && Driver_lint_scan.block_text other.arm_body
                 = Driver_lint_scan.block_text arm.arm_body
              && other.arm_span.Span.start_off < arm.arm_span.Span.start_off
            then
              warn st "W0007" arm.arm_span
                "this switch arm does the same thing as an earlier arm; merge \
                 them or fix one")
          arms)
    arms

and check_loop_progress st cond body =
  let vars = Driver_lint_scan.expr_reads cond in
  if
    vars <> []
    && Driver_lint_scan.constant_condition cond = None
    && (not (Driver_lint_scan.expr_has_call cond))
    && (not (Driver_lint_scan.block_has_call body))
    && not (Driver_lint_scan.block_has_exit body)
  then
    let writes = Driver_lint_scan.block_writes body in
    if List.for_all (fun v -> not (List.mem v writes)) vars then
      warn st "W0010" cond.espan
        (Printf.sprintf
           "this loop cannot make progress: nothing in the body changes `%s`, \
            and there is no `break`, `return`, or call that could end it"
           (String.concat "`, `" vars))

and walk_block st (blk : Ast.block) =
  List.iter (walk_stmt st) blk.bstmts;
  check_dead_stores st blk

and check_dead_stores st (blk : Ast.block) =
  let state = ref [] in
  let mark reads =
    state :=
      List.map
        (fun (name, span, read) -> (name, span, read || List.mem name reads))
        !state
  in
  let write name span =
    (match List.find_opt (fun (n, _, _) -> n = name) !state with
    | Some (_, prev_span, false) when not (String.starts_with ~prefix:"_" name)
      ->
        warn st "W0004" prev_span
          (Printf.sprintf
             "the value assigned to `%s` here is overwritten before it is ever \
              read"
             name)
    | Some _ | None -> ());
    state :=
      (name, span, false) :: List.filter (fun (n, _, _) -> n <> name) !state
  in
  List.iter
    (fun (s : Ast.stmt) ->
      match s.sdesc with
      | Ast.Stmt_decl item -> (
          match item.idesc with
          | Ast.Item_binding b -> (
              Option.iter
                (fun e -> mark (Driver_lint_scan.expr_reads e))
                b.binit;
              match (b.bpattern.pat_desc, b.binit) with
              | Ast.Pat_name id, Some _ -> write id.name id.nspan
              | Ast.Pat_name _, None -> ()
              | _ -> state := [])
          | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
          | Ast.Item_type_alias _ | Ast.Item_test _ | Ast.Item_comptime _
          | Ast.Item_invalid ->
              state := [])
      | Ast.Stmt_assign (target, op, e) -> (
          mark (Driver_lint_scan.expr_reads e);
          match target with
          | Ast.Target_expr { Ast.edesc = Ast.Expr_name [ id ]; _ } ->
              if op <> Ast.Assign then mark [ id.name ];
              write id.name id.nspan
          | Ast.Target_expr te ->
              mark (Driver_lint_scan.expr_reads te);
              state := []
          | Ast.Target_pattern _ -> state := [])
      | Ast.Stmt_expr e -> (
          mark (Driver_lint_scan.expr_reads e);
          match e.edesc with
          | Ast.Expr_if _ | Ast.Expr_switch _ | Ast.Expr_while _
          | Ast.Expr_block _ | Ast.Expr_closure _ ->
              state := []
          | _ -> ())
      | Ast.Stmt_return e | Ast.Stmt_break (_, e) ->
          Option.iter (fun e -> mark (Driver_lint_scan.expr_reads e)) e;
          state := []
      | Ast.Stmt_defer e | Ast.Stmt_errdefer e ->
          mark (Driver_lint_scan.expr_reads e)
      | Ast.Stmt_for (_, _, iter, _) ->
          mark (Driver_lint_scan.expr_reads iter);
          state := []
      | Ast.Stmt_continue _ | Ast.Stmt_invalid -> state := [])
    blk.bstmts

and walk_stmt st (s : Ast.stmt) =
  match s.sdesc with
  | Ast.Stmt_expr e -> walk_expr st e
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
          | Ast.Expr_name [ id ] ->
              if op <> Ast.Assign then mark_read st id.name
          | _ -> walk_expr st te)
      | Ast.Target_pattern pat -> declare_pattern st "variable" pat);
      walk_expr st e
  | Ast.Stmt_return e ->
      note_site st "unreachable";
      Option.iter (walk_expr st) e
  | Ast.Stmt_break (_, e) ->
      note_site st "unreachable";
      Option.iter (walk_expr st) e
  | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()
  | Ast.Stmt_defer e | Ast.Stmt_errdefer e ->
      if st.loop_depth > 0 then
        warn st "W0011" s.sspan
          "`defer` inside a loop registers one more deferred call on every \
           iteration, and they all run when the function returns; move it out \
           of the loop or use a block-scoped cleanup";
      walk_expr st e
  | Ast.Stmt_for (_, pat, iter, body) ->
      walk_expr st iter;
      st.loop_depth <- st.loop_depth + 1;
      with_scope st (fun () ->
          declare_pattern st "variable" pat;
          walk_block st body);
      st.loop_depth <- st.loop_depth - 1

and walk_item st (item : Ast.item) =
  with_allow st item (fun () ->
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
          walk_sig st f.fsig;
          Option.iter
            (fun body ->
              let saved_scopes = st.scopes in
              let saved_loop = st.loop_depth in
              let saved_declare = st.declare_bindings in
              st.scopes <- [] :: saved_scopes;
              st.declare_bindings <- true;
              st.loop_depth <- 0;
              List.iter
                (fun (p : Ast.param) ->
                  match p.pdesc with
                  | Ast.Param_name id ->
                      let b = declare st "parameter" id in
                      b.breads <- 1
                  | Ast.Param_pattern pat -> declare_pattern st "variable" pat
                  | Ast.Param_variadic -> ())
                f.fsig.params;
              walk_block st body;
              st.scopes <- saved_scopes;
              st.declare_bindings <- saved_declare;
              st.loop_depth <- saved_loop)
            f.fbody
      | Ast.Item_struct s ->
          List.iter (fun (f : Ast.field) -> walk_ty st f.fty) s.sfields
      | Ast.Item_enum e ->
          Option.iter (walk_ty st) e.ebacking;
          List.iter
            (fun (v : Ast.variant) ->
              List.iter (fun (f : Ast.field) -> walk_ty st f.fty) v.vpayload;
              Option.iter (walk_expr st) v.vdiscriminant)
            e.evariants
      | Ast.Item_type_alias a -> walk_ty st a.tty
      | Ast.Item_binding b ->
          Option.iter (walk_ty st) b.bty;
          Option.iter (walk_expr st) b.binit;
          if st.declare_bindings then declare_pattern st "variable" b.bpattern
      | Ast.Item_test t ->
          let saved_scopes = st.scopes in
          let saved_declare = st.declare_bindings in
          st.scopes <- [] :: saved_scopes;
          st.declare_bindings <- true;
          walk_block st t.test_body;
          st.scopes <- saved_scopes;
          st.declare_bindings <- saved_declare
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
  let st =
    {
      config;
      tracker;
      diags = [];
      bindings = [];
      scopes = [ [] ];
      narrowed = [];
      loop_depth = 0;
      suppressed = [];
      declare_bindings = false;
      module_conditional = false;
      active = [];
    }
  in
  List.iter (walk_item st) file.fitems;
  List.iter
    (fun b ->
      if
        b.breads = 0
        && (not (String.starts_with ~prefix:"_" b.bname))
        && b.bkind <> "parameter"
      then (
        st.active <- b.bactive;
        warn st "W0001" b.bspan
          (Printf.sprintf "unused %s `%s`" b.bkind b.bname)))
    st.bindings;
  st.diags

let sort_diags diags =
  List.sort
    (fun (a : Diagnostic.t) (b : Diagnostic.t) ->
      compare
        (a.span.Span.start_off, a.code, a.message)
        (b.span.Span.start_off, b.code, b.message))
    diags

(* Every syntax-level lint for one file at [config] levels: the
   control-flow families, unused declarations, naming when opted
   in, and the allow bookkeeping itself. Type-level families
   (deprecated, redundant_cast, unreachable, legacy_method) arrive
   from their own passes and are leveled by the caller. *)
let lint_file config (file : Ast.file) =
  let tracker = Driver_lint_allow.create config file in
  (* Sequenced with lets: finalize reads the used flags the
     producers set, and argument evaluation order is not specified. *)
  let syntax = syntax_warnings config tracker file in
  let unused = Driver_unused.unused_warnings_of_file ~config ~tracker file in
  let naming = Driver_lint_naming.warnings config tracker file in
  let allow = Driver_lint_allow.finalize tracker in
  sort_diags (syntax @ unused @ naming @ allow)

let lint_warnings_of_file (file : Ast.file) =
  let config = Driver_lint_config.default in
  let tracker = Driver_lint_allow.create config file in
  sort_diags (syntax_warnings config tracker file)

let lint_warnings target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  lint_warnings_of_file file

let lint_source config target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  lint_file config file
