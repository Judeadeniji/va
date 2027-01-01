open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let define_local = Typeck_pattern.define_local
let check_pattern = Typeck_pattern.check_pattern

let binding_kind = function
  | Ast.Bind_const -> Hir.Bind_const
  | Ast.Bind_comptime_const -> Hir.Bind_comptime_const
  | Ast.Bind_var -> Hir.Bind_var

let visibility = function Ast.Private -> Hir.Private | Ast.Pub -> Hir.Pub

let register_alias ctx env ptr_name (init : Ast.expr) =
  let rec root (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name [ id ] -> Some id.Ast.name
    | Ast.Expr_field (r, field) ->
        Option.map (fun base -> base ^ "." ^ field.Ast.name) (root r)
    | Ast.Expr_index (r, _) -> root r
    | _ -> None
  in
  match init.Ast.edesc with
  | Ast.Expr_unary (Ast.Addr, operand) -> (
      match root operand with
      | Some target -> (
          let root_name =
            match String.index_opt target '.' with
            | Some i -> String.sub target 0 i
            | None -> target
          in
          match Name_res.lookup env root_name with
          | Some sym ->
              ctx.aliases :=
                (ptr_name, target, sym.Name_res.sspan, init.Ast.espan)
                :: !(ctx.aliases)
          | None -> ())
      | None -> ())
  | _ -> ()

open Typeck_stmt_const

let check_binding_ctx checker ctx env (b : Ast.binding) span =
  (* Declarations destructure products only: a pattern that can fail to
     match belongs in a switch, where every case is handled. *)
  let rec check_irrefutable (pat : Ast.pattern) =
    match pat.Ast.pat_desc with
    | Ast.Pat_wildcard | Ast.Pat_name _ | Ast.Pat_invalid -> ()
    | Ast.Pat_tuple pats -> List.iter check_irrefutable pats
    | Ast.Pat_record (_, fields) ->
        List.iter (fun (_, sub) -> Option.iter check_irrefutable sub) fields
    | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _ | Ast.Pat_type _ ->
        error ctx "E0316" pat.Ast.pat_span
          "this pattern can fail to match, so it cannot be used in a \
           declaration. Destructure with names or `_`, or use `switch` to \
           handle each case"
  in
  check_irrefutable b.bpattern;
  (match b.bpattern.Ast.pat_desc with
  | Ast.Pat_wildcard ->
      let kw =
        match b.bkind with
        | Ast.Bind_const -> "const"
        | Ast.Bind_comptime_const -> "comptime const"
        | Ast.Bind_var -> "var"
      in
      error ctx "E0307" b.bpattern.Ast.pat_span
        ("`" ^ kw
       ^ " _ = ...` does not declare anything. To discard a value, write `_ = \
          ...`")
  | Ast.Pat_name _ | Ast.Pat_tuple _ | Ast.Pat_record _ | Ast.Pat_literal _
  | Ast.Pat_range _ | Ast.Pat_path _ | Ast.Pat_type _ | Ast.Pat_invalid ->
      ());
  (match (b.bpattern.Ast.pat_desc, b.binit) with
  | Ast.Pat_name id, Some init -> register_alias ctx env id.Ast.name init
  | _ -> ());
  let annotated = Option.map (T.resolve_ty ctx) b.bty in
  (* A tuple pattern against a list literal expects a tuple, not an
     array: [const [a, b] = [20, 22]] destructures a pair. *)
  let expected =
    match (annotated, b.bpattern.Ast.pat_desc, b.binit) with
    | None, Ast.Pat_tuple pats, Some { Ast.edesc = Ast.Expr_list elems; _ }
      when List.length pats = List.length elems ->
        let rec hole (pat : Ast.pattern) : Hir.ty =
          match pat.Ast.pat_desc with
          | Ast.Pat_tuple sub -> Hir.Ty_tuple (List.map hole sub)
          | Ast.Pat_wildcard | Ast.Pat_name _ | Ast.Pat_record _
          | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
          | Ast.Pat_type _ | Ast.Pat_invalid ->
              Hir.Ty_invalid
        in
        Some (Hir.Ty_tuple (List.map hole pats))
    | _ -> annotated
  in
  let reexport_template =
    match (ctx.in_fn_body, b.bkind, b.bpattern.Ast.pat_desc, b.binit) with
    | false, (Ast.Bind_const | Ast.Bind_comptime_const), Ast.Pat_name id, Some _
      -> (
        match
          List.find_opt (fun lr -> lr.lr_name = id.name) ctx.local_reexports
        with
        | Some { lr_member = { Hir.mem_kind = Hir.Member_template _; _ }; _ } ->
            true
        | _ -> false)
    | _ -> false
  in
  let hinit =
    if reexport_template then
      Option.map
        (fun (init : Ast.expr) ->
          {
            Hir.edesc =
              (let rec path_of (e : Ast.expr) =
                 match e.Ast.edesc with
                 | Ast.Expr_name path ->
                     Some (List.map (fun (i : Ast.ident) -> i.name) path)
                 | Ast.Expr_field (recv, field) ->
                     Option.map (fun p -> p @ [ field.Ast.name ]) (path_of recv)
                 | _ -> None
               in
               match path_of init with
               | Some path -> Hir.Expr_name path
               | None -> Hir.Expr_invalid);
            ety = Hir.Ty_invalid;
            espan = init.Ast.espan;
          })
        b.binit
    else Option.map (checker.expr ctx env ~expected) b.binit
  in
  let ty =
    match (annotated, hinit) with
    | Some t, Some init ->
        Typeck_expr.check_assignable ctx init.espan init.ety t "binding";
        if T.has_invalid t then init.ety else t
    | Some t, None ->
        if b.bkind <> Ast.Bind_var then
          error ctx "E0300" span "immutable binding requires an initializer";
        if not (T.zero_initializable t) then
          error ctx "E0300" span
            ("type " ^ Hir_pp.ty_to_string t
           ^ " has no valid zero value; initialize it explicitly");
        t
    | None, Some init when reexport_template -> (
        match b.bpattern.Ast.pat_desc with
        | Ast.Pat_name id -> (
            match
              List.find_opt (fun lr -> lr.lr_name = id.name) ctx.local_reexports
            with
            | Some lr -> lr.lr_member.Hir.mem_ty
            | None -> init.ety)
        | _ -> init.ety)
    | None, Some init -> init.ety
    | None, None ->
        error ctx "E0300" span "binding needs a type annotation or initializer";
        Hir.Ty_invalid
  in
  (* Compile-time value tracking. A [comptime const] must evaluate at
     compile time wherever it is declared; a plain [const] (or bare
     binding) whose initializer happens to be compile-time evaluable is
     also visible to comptime, array lengths, and comptime arguments.
     Anything else shadows a comptime const of the same name. *)
  let ctx' =
    match (b.bkind, b.bpattern.Ast.pat_desc, b.binit) with
    | Ast.Bind_comptime_const, Ast.Pat_name id, Some init -> (
        if (not ctx.in_fn_body) && List.mem id.name ctx.comptime_failed then
          (* Already reported while evaluating module consts. *)
          ctx
        else if reads_runtime_local ctx env init then (
          error ctx "E0318" init.espan
            ("comptime const `" ^ id.name
           ^ "` must be known at compile time, but its initializer uses a \
              runtime value. Use literals, other comptime consts, \
              @size_of/@align_of/@offset_of, or a plain `const` for a runtime \
              value");
          add_comptime ctx id.name (Typeck_comptime.VInt 0L))
        else
          match eval_const_init ctx init with
          | Ok value ->
              check_const_range ctx span id.name annotated value;
              add_comptime
                ?width:
                  (match annotated with
                  | Some ty -> width_name_of_ty ty
                  | None -> None)
                ctx id.name value
          | Error reason ->
              if
                List.exists
                  (fun name -> List.mem name ctx.current_comptime_params)
                  (Typeck_comptime_env.free_names init)
              then
                (* Depends on a comptime parameter: known at each
                   specialized call site, not here. *)
                shadow_comptime ctx [ id.name ]
              else (
                error ctx "E0318" init.espan
                  (match reason with
                  | Some msg ->
                      "comptime const `" ^ id.name
                      ^ "` cannot be computed at compile time: " ^ msg
                  | None ->
                      "comptime const `" ^ id.name
                      ^ "` must be known at compile time, but its initializer \
                         is not compile-time evaluable. Use literals, other \
                         comptime consts, @size_of/@align_of/@offset_of, or a \
                         plain `const` for a runtime value");
                add_comptime ctx id.name (Typeck_comptime.VInt 0L)))
    | Ast.Bind_comptime_const, (Ast.Pat_tuple _ | Ast.Pat_record _), Some init
      -> (
        match eval_const_init ctx init with
        | Ok value -> (
            match const_pattern_values b.bpattern value with
            | Some values ->
                List.fold_left
                  (fun ctx (name, v) -> add_comptime ctx name v)
                  ctx values
            | None ->
                error ctx "E0318" span
                  "this comptime const pattern does not match its initializer. \
                   Check the pattern against the value";
                shadow_comptime ctx (pattern_names b.bpattern))
        | Error reason ->
            error ctx "E0318" init.espan
              (match reason with
              | Some msg ->
                  "comptime const cannot be computed at compile time: " ^ msg
              | None ->
                  "comptime const must be known at compile time, but its \
                   initializer is not compile-time evaluable. Use literals or \
                   other comptime consts, or a plain `const` for a runtime \
                   value");
            shadow_comptime ctx (pattern_names b.bpattern))
    | Ast.Bind_comptime_const, Ast.Pat_wildcard, _ ->
        (* Already reported above: discard is written `_ = ...`. *)
        shadow_comptime ctx (pattern_names b.bpattern)
    | Ast.Bind_comptime_const, _, _ ->
        error ctx "E0318" span
          "comptime const must bind a name or destructure a tuple or struct \
           with an initializer, for example `comptime const N = 42`";
        shadow_comptime ctx (pattern_names b.bpattern)
    | Ast.Bind_const, _, Some init ->
        comptime_ctx_of_init
          ?width:
            (match annotated with
            | Some ty -> width_name_of_ty ty
            | None -> None)
          ctx env b.bpattern init
    | Ast.Bind_var, _, _ | _, _, None ->
        shadow_comptime ctx (pattern_names b.bpattern)
  in
  let mutable_ = b.bkind = Ast.Bind_var in
  let decl =
    match b.bkind with
    | Ast.Bind_const -> Name_res.Decl_const
    | Ast.Bind_comptime_const -> Name_res.Decl_comptime_const
    | Ast.Bind_var -> Name_res.Decl_var
  in
  let env', hpat =
    Typeck_pattern.check_pattern_kind checker ctx env ty mutable_ decl
      b.bpattern
  in
  let ctx' =
    match (b.bkind, b.bpattern.Ast.pat_desc, b.binit) with
    | Ast.Bind_const, Ast.Pat_name id, Some init -> (
        match Typeck_narrow.facts_of ctx env init with
        | [] -> ctx'
        | facts ->
            let span =
              match Name_res.lookup env' id.name with
              | Some sym -> sym.Name_res.sspan
              | None -> id.nspan
            in
            {
              ctx' with
              guard_aliases =
                (id.name, span, facts, ref true) :: ctx'.guard_aliases;
            })
    | _ -> ctx'
  in
  ( ctx',
    env',
    {
      Hir.idesc =
        Hir.Item_binding
          {
            bkind = binding_kind b.bkind;
            bpattern = hpat;
            bty = ty;
            binit = hinit;
            bvis = visibility b.bvis;
          };
      ispan = span;
    } )

let check_binding checker ctx env b span =
  let _, env', hitem = check_binding_ctx checker ctx env b span in
  (env', hitem)

let rec check_block checker ctx env ~expected (block : Ast.block) : Hir.block =
  let env = Name_res.push_scope env in
  (* A block diverges when control cannot fall through its end: a
     return/break/continue, [panic]/[unreachable], or an if/switch
     whose every branch diverges. A user binding named [panic] shadows
     the builtin and does not count. *)
  let rec expr_diverges env (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_unreachable -> true
    | Ast.Expr_call
        ({ Ast.edesc = Ast.Expr_name [ { Ast.name = "panic"; _ } ]; _ }, _) ->
        Name_res.lookup env "panic" = None
    | Ast.Expr_if ife -> (
        block_diverges env ife.Ast.if_then
        &&
        match ife.Ast.if_else with
        | Some (Ast.Else_block b) -> block_diverges env b
        | Some (Ast.Else_if x) -> expr_diverges env x
        | None -> false)
    | Ast.Expr_switch (_, arms) ->
        List.exists (fun arm -> arm.Ast.arm_pat = None) arms
        && List.for_all (fun arm -> block_diverges env arm.Ast.arm_body) arms
    | Ast.Expr_block b | Ast.Expr_unsafe b | Ast.Expr_comptime b ->
        block_diverges env b
    | _ -> false
  and stmt_diverges env (s : Ast.stmt) =
    match s.Ast.sdesc with
    | Ast.Stmt_return _ | Ast.Stmt_break _ | Ast.Stmt_continue _ -> true
    | Ast.Stmt_expr e -> expr_diverges env e
    | _ -> false
  and block_diverges env (b : Ast.block) =
    List.exists (stmt_diverges env) b.Ast.bstmts
  in
  (* Early-exit narrowing: if (@is_error(v)) { return } narrows v to the
     success type for the rest of the block (and symmetric else case). *)
  let ctx_after_stmt ctx env (stmt : Ast.stmt) =
    match stmt.Ast.sdesc with
    | Ast.Stmt_expr { Ast.edesc = Ast.Expr_if ife; _ } ->
        let facts = Typeck_narrow.facts_of ctx env ife.Ast.if_cond in
        (* Whichever side diverges, the fallthrough proves the other
           side, else-if chains included: after
           [if @is_error(v) { panic(..) } else if v != 42 { .. }] the
           error case is gone either way. *)
        let then_diverges = block_diverges env ife.Ast.if_then in
        let else_diverges =
          match ife.Ast.if_else with
          | Some (Ast.Else_block b) -> block_diverges env b
          | Some (Ast.Else_if x) -> expr_diverges env x
          | None -> false
        in
        if then_diverges && not else_diverges then
          Typeck_narrow.apply ctx facts ~then_side:false
        else if else_diverges && not then_diverges then
          Typeck_narrow.apply ctx facts ~then_side:true
        else ctx
    | Ast.Stmt_expr
        {
          Ast.edesc =
            Ast.Expr_call
              ( { Ast.edesc = Ast.Expr_name [ { Ast.name = "assert"; _ } ]; _ },
                cond :: _ );
          _;
        }
      when Name_res.lookup env "assert" = None ->
        (* [assert(cond, msg)] panics when cond is false, so past it
           cond holds. [debug_assert] does not narrow: it may be
           compiled out, and then nothing was proved. *)
        Typeck_narrow.apply ctx
          (Typeck_narrow.facts_of ctx env cond.Ast.arg_expr)
          ~then_side:true
    | Ast.Stmt_expr { Ast.edesc = Ast.Expr_switch (scrut, arms); _ } -> (
        (* Arms that diverge rule their variant out for the rest of
           the block: after [switch s { case S.A { return } case
           S.B {} }] only B can still arrive, so a later switch over
           s needs no A arm. A diverging else arm rules out every
           variant no fallthrough arm can still produce. Guarded arms
           never rule anything out on their own. *)
        match Typeck_narrow.place_of ctx env scrut with
        | Some (key, declared, span) -> (
            match Typeck_narrow.case_names ctx declared with
            | Some all ->
                let arm_variant (arm : Ast.arm) =
                  match arm.Ast.arm_pat with
                  | Some { Ast.pat_desc = Ast.Pat_path path; _ } ->
                      let names =
                        List.map (fun (id : Ast.ident) -> id.name) path
                      in
                      Some (List.hd (List.rev names))
                  | Some
                      {
                        Ast.pat_desc =
                          Ast.Pat_literal { Ast.lkind = Ast.Lit_bool; ltext; _ };
                        _;
                      } ->
                      Some ltext
                  | _ -> None
                in
                let is_catchall (arm : Ast.arm) =
                  match arm.Ast.arm_pat with
                  | None | Some { Ast.pat_desc = Ast.Pat_wildcard; _ } -> true
                  | _ -> false
                in
                let fallthrough_variants =
                  List.filter_map
                    (fun arm ->
                      if block_diverges env arm.Ast.arm_body then None
                      else arm_variant arm)
                    arms
                in
                let catchall_diverges =
                  List.exists
                    (fun arm ->
                      is_catchall arm && arm.Ast.arm_guard = None
                      && block_diverges env arm.Ast.arm_body)
                    arms
                in
                let excluded =
                  if catchall_diverges then
                    List.filter
                      (fun v -> not (List.mem v fallthrough_variants))
                      all
                  else
                    List.filter_map
                      (fun arm ->
                        match arm_variant arm with
                        | Some v
                          when arm.Ast.arm_guard = None
                               && block_diverges env arm.Ast.arm_body
                               && not (List.mem v fallthrough_variants) ->
                            Some v
                        | _ -> None)
                      arms
                in
                {
                  ctx with
                  excluded_variants =
                    List.map (fun v -> (key, v, ref true, span)) excluded
                    @ ctx.excluded_variants;
                }
            | None -> ctx)
        | None -> ctx)
    | Ast.Stmt_expr { Ast.edesc = Ast.Expr_while (_, cond, _, body); _ } ->
        (* After [while <check> { ... }] the check is false, unless the
           body can break out while it still holds. *)
        let rec scan_block (b : Ast.block) = List.exists scan_stmt b.Ast.bstmts
        and scan_stmt (st : Ast.stmt) =
          match st.Ast.sdesc with
          | Ast.Stmt_break _ -> true
          | Ast.Stmt_expr e -> scan_expr e
          | Ast.Stmt_decl _ | Ast.Stmt_assign _ | Ast.Stmt_return _
          | Ast.Stmt_continue _ | Ast.Stmt_defer _ | Ast.Stmt_errdefer _
          | Ast.Stmt_for _ | Ast.Stmt_invalid ->
              false
        and scan_expr (e : Ast.expr) =
          match e.Ast.edesc with
          | Ast.Expr_if ife -> (
              scan_block ife.Ast.if_then
              ||
              match ife.Ast.if_else with
              | Some (Ast.Else_block b) -> scan_block b
              | Some (Ast.Else_if x) -> scan_expr x
              | None -> false)
          | Ast.Expr_block b -> scan_block b
          | Ast.Expr_switch (_, arms) ->
              List.exists (fun arm -> scan_block arm.Ast.arm_body) arms
          | _ -> false
        in
        if scan_block body then ctx
        else
          Typeck_narrow.apply ctx
            (Typeck_narrow.facts_of ctx env cond)
            ~then_side:false
    | _ -> ctx
  in
  let rec go ctx env acc = function
    | [] -> (ctx, env, List.rev acc)
    | stmt :: rest ->
        let ctx', env', hstmts = check_stmt_ctx checker ctx env stmt in
        go (ctx_after_stmt ctx' env stmt) env' (List.rev_append hstmts acc) rest
  in
  let hstmts =
    match List.rev block.bstmts with
    | { Ast.sdesc = Ast.Stmt_expr last; sspan } :: rev_rest ->
        let ctx', env', hrest = go ctx env [] (List.rev rev_rest) in
        let hlast = checker.expr ctx' env' ~expected last in
        hrest @ [ { Hir.sdesc = Hir.Stmt_expr hlast; sspan } ]
    | _ ->
        let _, _, hstmts = go ctx env [] block.bstmts in
        hstmts
  in
  let bty =
    match List.rev hstmts with
    | { Hir.sdesc = Hir.Stmt_expr e; _ } :: _ -> e.ety
    | { Hir.sdesc = Hir.Stmt_return _; _ } :: _
    | { Hir.sdesc = Hir.Stmt_break _; _ } :: _
    | { Hir.sdesc = Hir.Stmt_continue _; _ } :: _ ->
        Hir.Ty_never
    | _ -> Hir.Ty_void
  in
  { Hir.bstmts = hstmts; bty; bspan = block.bspan }

and check_stmt_ctx checker ctx env (stmt : Ast.stmt) =
  let span = stmt.sspan in
  let one desc = { Hir.sdesc = desc; sspan = span } in
  match stmt.sdesc with
  | Ast.Stmt_decl item -> (
      match item.idesc with
      | Ast.Item_binding b ->
          let ctx', env', hitem =
            check_binding_ctx checker ctx env b item.ispan
          in
          (ctx', env', [ one (Hir.Stmt_decl hitem) ])
      | Ast.Item_fn f -> (
          (* A local named function is a closure binding: it captures
             locals by copy like [fn(...) { ... }] values do, so calls
             use the closure calling convention. *)
          match f.fbody with
          | None ->
              error ctx "E0300" span
                "a function without a body cannot be declared \
                 inside                  another function. Move it to the top \
                 level of the file";
              ( shadow_comptime ctx [ f.fname.name ],
                env,
                [
                  one (Hir.Stmt_decl Hir.{ idesc = Item_invalid; ispan = span });
                ] )
          | Some body ->
              let closure_expr : Ast.expr =
                { Ast.edesc = Ast.Expr_closure (f.fsig, body); espan = span }
              in
              let binding : Ast.binding =
                {
                  Ast.bkind = Ast.Bind_const;
                  bpattern =
                    {
                      Ast.pat_desc = Ast.Pat_name f.fname;
                      pat_span = f.fname.nspan;
                    };
                  bty = None;
                  binit = Some closure_expr;
                  bvis = Ast.Private;
                }
              in
              let ctx', env', hitem =
                check_binding_ctx checker ctx env binding span
              in
              (match hitem.Hir.idesc with
              | Hir.Item_binding { binit = Some init; _ } -> (
                  match init.Hir.edesc with
                  | Hir.Expr_closure (_, _, captures, _) ->
                      if List.mem_assoc f.fname.name captures then
                        error ctx "E0300" span
                          ("local function `" ^ f.fname.name
                         ^ "` cannot call itself. Move it to the top \
                            level                             of the file if \
                            it needs recursion")
                  | _ -> ())
              | _ -> ());
              (ctx', env', [ one (Hir.Stmt_decl hitem) ]))
      | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
      | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid ->
          let hitem = checker.item ctx env item in
          (* Local declarations introduce names for following statements. *)
          let env' =
            match item.idesc with
            | Ast.Item_fn f ->
                let ty =
                  match hitem.idesc with
                  | Hir.Item_fn hf ->
                      Hir.Ty_fn
                        {
                          Hir.params =
                            List.map
                              (fun p -> (p.Hir.pname, p.Hir.pty, p.Hir.prest))
                              hf.fparams;
                          ret = hf.fret;
                          variadic = hf.fvariadic;
                          comptime_params = [];
                        }
                  | _ -> Hir.Ty_invalid
                in
                define_local ctx env f.fname.name ty false f.fname.nspan
            | Ast.Item_binding _ | Ast.Item_struct _ | Ast.Item_enum _
            | Ast.Item_type_alias _ | Ast.Item_test _ | Ast.Item_comptime _
            | Ast.Item_invalid ->
                env
          in
          (ctx, env', [ one (Hir.Stmt_decl hitem) ]))
  | Ast.Stmt_expr e ->
      let he = checker.expr ctx env ~expected:None e in
      (match he.ety with
      | Hir.Ty_error_union _ ->
          error ctx "E0310" e.espan
            ("this value can be an error (" ^ Hir_pp.ty_to_string he.ety
           ^ "), and discarding it would silently drop the error. Handle \
              it                with `switch`, propagate it with `?`, or write \
              `_ = ...` to                discard it explicitly")
      | _ -> ());
      (ctx, env, [ one (Hir.Stmt_expr he) ])
  | Ast.Stmt_assign (target, op, rhs) ->
      check_assign_ctx checker ctx env target op rhs span
  | Ast.Stmt_return e ->
      if ctx.in_defer then
        error ctx "E0315" span "return inside defer is an error";
      let he = Option.map (checker.expr ctx env ~expected:ctx.ret_ty) e in
      ctx.returns :=
        ((match he with Some value -> value.ety | None -> Hir.Ty_void), span)
        :: !(ctx.returns);
      (match (ctx.ret_ty, he) with
      | Some ret, Some value ->
          Typeck_expr.check_assignable ctx value.espan value.ety ret
            "return value"
      | Some ret, None ->
          if not (Typeck_return.is_void_like ret) then
            error ctx "E0314" span
              ("missing return value: this function returns "
             ^ Hir_pp.ty_to_string ret
             ^ ", so `return` needs a value, for example `return ...` \
                with                 a " ^ Hir_pp.ty_to_string ret ^ " after it"
              )
      | None, _ -> ());
      (ctx, env, [ one (Hir.Stmt_return he) ])
  | Ast.Stmt_break (label, e) ->
      let label = Option.map (fun id -> id.Ast.name) label in
      if ctx.in_defer then
        error ctx "E0315" span "break inside defer is an error";
      let he = Option.map (checker.expr ctx env ~expected:None) e in
      (match
         List.find_opt (fun (l, _) -> l = label || label = None) ctx.loops
       with
      | Some (_, break_ty) -> (
          match he with
          | Some value -> (
              match !break_ty with
              | None -> break_ty := Some value.ety
              | Some existing -> (
                  match T.unify ctx existing value.ety with
                  | Some t -> break_ty := Some t
                  | None ->
                      error ctx "E0315" span
                        "break values in one loop must share a type"))
          | None -> ())
      | None ->
          if not ctx.in_comptime then
            error ctx "E0315" span "break outside a loop (or unknown label)");
      (ctx, env, [ one (Hir.Stmt_break (label, he)) ])
  | Ast.Stmt_continue label ->
      let label = Option.map (fun id -> id.Ast.name) label in
      if ctx.in_defer then
        error ctx "E0315" span "continue inside defer is an error";
      if not (List.exists (fun (l, _) -> l = label || label = None) ctx.loops)
      then error ctx "E0315" span "continue outside a loop (or unknown label)";
      (ctx, env, [ one (Hir.Stmt_continue label) ])
  | Ast.Stmt_defer e ->
      let he = checker.expr { ctx with in_defer = true } env ~expected:None e in
      (ctx, env, [ one (Hir.Stmt_defer he) ])
  | Ast.Stmt_errdefer e ->
      let he = checker.expr { ctx with in_defer = true } env ~expected:None e in
      (ctx, env, [ one (Hir.Stmt_errdefer he) ])
  | Ast.Stmt_for (label, pat, iterable, body) ->
      let label = Option.map (fun id -> id.Ast.name) label in
      let hiter = checker.expr ctx env ~expected:None iterable in
      let elem_ty =
        match hiter.ety with
        | Hir.Ty_slice (elem, _) -> elem
        | Hir.Ty_array (_, elem) -> elem
        | Hir.Ty_range elem -> elem
        | Hir.Ty_str -> Hir.Ty_char
        | t ->
            error ctx "E0305" iterable.espan
              ("for loop over non-iterable type " ^ Hir_pp.ty_to_string t);
            Hir.Ty_invalid
      in
      let body_env, hpat =
        check_pattern checker ctx (Name_res.push_scope env) elem_ty false pat
      in
      let break_ty = ref None in
      List.iter (invalidate_narrowing_name ctx) (mutated_names body);
      let ctx' =
        shadow_comptime
          { ctx with loops = (label, break_ty) :: ctx.loops }
          (pattern_names pat)
      in
      let hbody = check_block checker ctx' body_env ~expected:None body in
      (ctx, env, [ one (Hir.Stmt_for (label, hpat, hiter, hbody)) ])
  | Ast.Stmt_invalid -> (ctx, env, [ one Hir.Stmt_invalid ])

and check_stmt checker ctx env stmt =
  let _, env', hstmts = check_stmt_ctx checker ctx env stmt in
  (env', hstmts)

and check_assign_ctx checker ctx env target op rhs span =
  let one desc = { Hir.sdesc = desc; sspan = span } in
  match target with
  | Ast.Target_pattern pat ->
      (* Bare pattern assignment only reassigns existing [var] names.
         Declarations write [const [a, b] = ...] or [var [a, b] = ...]. *)
      let hrhs = checker.expr ctx env ~expected:None rhs in
      let _, hpat =
        check_pattern checker ctx (Name_res.push_scope env) hrhs.ety true pat
      in
      let rec validate env (hp : Hir.pattern) =
        match hp.Hir.pdesc with
        | Hir.Pat_name name -> (
            match Name_res.lookup env name with
            | None ->
                error ctx "E0307" hp.Hir.pspan
                  ("`" ^ name ^ "` has not been declared. Write `const " ^ name
                 ^ " = ...` for a value that never changes, or `var " ^ name
                 ^ " = ...` if it changes; a bare pattern only reassigns \
                    existing `var` names");
                define_local ctx env name hp.Hir.pty true hp.Hir.pspan
            | Some sym ->
                if not sym.smutable then
                  error ctx "E0307" hp.Hir.pspan
                    (match sym.sdecl with
                    | Name_res.Decl_const ->
                        "cannot assign to `" ^ name
                        ^ "` because it was declared with `const`. Declare it \
                           as `var " ^ name ^ " = ...` if it needs to change"
                    | Name_res.Decl_comptime_const ->
                        "cannot assign to `" ^ name
                        ^ "` because it was declared with `comptime const`. \
                           Declare it as `var " ^ name
                        ^ " = ...` if it needs to change"
                    | Name_res.Decl_var | Name_res.Decl_param
                    | Name_res.Decl_pattern | Name_res.Decl_other ->
                        "cannot assign to `" ^ name
                        ^ "` because it is immutable. Declare it as `var "
                        ^ name ^ " = ...` if it needs to change");
                if sym.skind = Name_res.Module_binding && ctx.unsafe_depth = 0
                then
                  error ctx "E0400" hp.Hir.pspan
                    "writing a mutable module global requires an unsafe block";
                Typeck_expr.check_assignable ctx hp.Hir.pspan hp.Hir.pty sym.sty
                  "assignment";
                invalidate_narrowing ctx env name;
                env)
        | Hir.Pat_wildcard -> env
        | Hir.Pat_tuple pats -> List.fold_left validate env pats
        | Hir.Pat_record (_, fields) ->
            List.fold_left (fun env (_, sub) -> validate env sub) env fields
        | Hir.Pat_invalid -> env
        | Hir.Pat_literal _ | Hir.Pat_range _ | Hir.Pat_path _ | Hir.Pat_type _
          ->
            error ctx "E0307" hp.Hir.pspan
              "this pattern cannot be assigned to. A bare pattern only \
               reassigns existing `var` names; use `const` or `var` to declare \
               new names";
            env
      in
      let env' = validate env hpat in
      (ctx, env', [ one (Hir.Stmt_assign (Hir.Target_pattern hpat, op, hrhs)) ])
  | Ast.Target_expr place -> (
      match place.edesc with
      | Ast.Expr_name [ id ] when id.name = "_" && op = Ast.Assign ->
          (* Explicit discard: evaluate the value, bind nothing. Error
             unions may be discarded this way; must-consume values are
             still caught by flow analysis on the dropped value. *)
          let hrhs = checker.expr ctx env ~expected:None rhs in
          if Typeck_race.contains_must_consume ctx hrhs.ety then
            error ctx "E0501" rhs.espan
              "this value must be finished exactly once, so it cannot \
               be                discarded with `_ = ...`. Finish it with one \
               of its declared                finishers, or transfer it to \
               another owner";
          let hpat =
            { Hir.pdesc = Hir.Pat_wildcard; pty = hrhs.ety; pspan = id.nspan }
          in
          ( ctx,
            env,
            [ one (Hir.Stmt_assign (Hir.Target_pattern hpat, op, hrhs)) ] )
      | Ast.Expr_name [ id ] when id.name = "_" ->
          error ctx "E0307" id.nspan
            "`_` discards a value and cannot be changed. Write `_ = ...` \
             to              discard";
          let hrhs = checker.expr ctx env ~expected:None rhs in
          (ctx, env, [ one (Hir.Stmt_expr hrhs) ])
      | Ast.Expr_name [ id ] when op = Ast.Assign -> (
          match Name_res.lookup env id.name with
          | None ->
              error ctx "E0307" id.nspan
                ("`" ^ id.name ^ "` has not been declared. Write `const "
               ^ id.name ^ " = ...` for a value that never changes, or `var "
               ^ id.name ^ " = ...` if it changes");
              let hrhs = checker.expr ctx env ~expected:None rhs in
              let env' = define_local ctx env id.name hrhs.ety true id.nspan in
              let hplace = checker.expr ctx env' ~expected:None place in
              ( ctx,
                env',
                [ one (Hir.Stmt_assign (Hir.Target_expr hplace, op, hrhs)) ] )
          | Some sym ->
              let is_self = id.name = "self" && sym.skind = Name_res.Param in
              if is_self then
                error ctx "E0307" span
                  "cannot assign to `self`; mutate through it (`self.field = \
                   ...`) or bind a local copy (`var copy = self`)"
              else if not sym.smutable then
                error ctx "E0307" span
                  (match sym.sdecl with
                  | Name_res.Decl_const ->
                      "cannot assign to `" ^ id.name
                      ^ "` because it was declared with `const`. Declare it as \
                         `var " ^ id.name ^ " = ...` if it needs to change"
                  | Name_res.Decl_comptime_const ->
                      "cannot assign to `" ^ id.name
                      ^ "` because it was declared with `comptime const`. \
                         Declare it as `var " ^ id.name
                      ^ " = ...` if it needs to change"
                  | Name_res.Decl_var | Name_res.Decl_param
                  | Name_res.Decl_pattern | Name_res.Decl_other ->
                      "cannot assign to `" ^ id.name
                      ^ "` because it is immutable. Declare it as `var "
                      ^ id.name ^ " = ...` if it needs to change");
              if sym.skind = Name_res.Module_binding && ctx.unsafe_depth = 0
              then
                error ctx "E0400" span
                  "writing a mutable module global requires an unsafe block";
              let hrhs =
                checker.expr ctx env
                  ~expected:(if is_self then None else Some sym.sty)
                  rhs
              in
              if not is_self then
                Typeck_expr.check_assignable ctx rhs.espan hrhs.ety sym.sty
                  "assignment";
              invalidate_narrowing ctx env id.name;
              let hplace = checker.expr ctx env ~expected:None place in
              ( ctx,
                env,
                [ one (Hir.Stmt_assign (Hir.Target_expr hplace, op, hrhs)) ] ))
      | _ ->
          (* Mutation through a pre-narrowing alias is rejected while the
             target is narrowed (D-ERR-3). *)
          (match place.Ast.edesc with
          | Ast.Expr_unary (Ast.Deref, { Ast.edesc = Ast.Expr_name [ pid ]; _ })
            -> (
              match
                List.find_opt
                  (fun (ptr, _, _, _) -> ptr = pid.Ast.name)
                  !(ctx.aliases)
              with
              | Some (_, target, _, _) when narrowing_active ctx env target ->
                  error ctx "E0307" span
                    ("mutation through alias `" ^ pid.Ast.name ^ "` while `"
                   ^ target
                   ^ "` was already checked and is being treated as its \
                      success type here. Assign to a new variable instead of \
                      changing `" ^ target ^ "`")
              | _ -> ())
          | _ -> ());
          let hplace =
            match place.edesc with
            | Ast.Expr_name [ id ] when Name_res.lookup env id.name = None ->
                (* The declared-first diagnostic below replaces the
                   generic not-defined error for this name. *)
                checker.expr
                  { ctx with diags = ref [] }
                  env ~expected:None place
            | _ -> checker.expr ctx env ~expected:None place
          in
          (* D-VAL-1/D-TYP-6: compound assignment and index assignment
             require mutable access at the binding level. Parameters carry
             the caller's mutable access for slice elements. *)
          (match place.edesc with
          | Ast.Expr_name [ id ] -> (
              match Name_res.lookup env id.name with
              | None ->
                  error ctx "E0307" id.nspan
                    ("`" ^ id.name ^ "` has not been declared. Write `var "
                   ^ id.name ^ " = ...` first if it needs to change, or `const "
                   ^ id.name ^ " = ...` for a value that never changes")
              | Some sym when not sym.smutable ->
                  error ctx "E0307" span
                    ("cannot assign to `" ^ id.name
                   ^ "` because it is immutable. Declare it as `var " ^ id.name
                   ^ " = ...` if it needs to change")
              | Some _ -> ())
          | _ -> (
              (* A place is read-only when writing it would write through
                 a []const or str view, or into a const local or global
                 value, at any step: view[0].used, view[0].inner.x, and
                 s.inner.x for const s are writes through the read-only
                 root, not just view[0] and s.x. A pointer step stops
                 the walk: taking a mutable pointer to a const place
                 already requires unsafe, and the pointee is the
                 pointer's to write. A parameter root reached through
                 an index step is the caller's storage, so xs[0].used
                 and s.xs[0] stay writable for []T parameters; a pure
                 field chain from a parameter writes the parameter
                 value itself and stays read-only. *)
              let rec readonly_place through_index (e : Ast.expr) =
                let recv_ty recv =
                  (checker.expr
                     { ctx with diags = ref [] }
                     env ~expected:None recv)
                    .ety
                in
                match e.Ast.edesc with
                | Ast.Expr_field (recv, _) -> (
                    match recv_ty recv with
                    | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ -> None
                    | _ -> readonly_place through_index recv)
                | Ast.Expr_index (recv, _) | Ast.Expr_slice (recv, _, _, _) -> (
                    match recv_ty recv with
                    | Hir.Ty_slice (_, true) -> Some `Immutable_slice
                    | Hir.Ty_str -> Some `Str
                    | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ -> None
                    | _ -> readonly_place true recv)
                | Ast.Expr_name [ id ] -> (
                    match Name_res.lookup env id.name with
                    | Some sym
                      when (not sym.smutable)
                           && (sym.skind = Name_res.Local
                              || sym.skind = Name_res.Module_binding
                              || sym.skind = Name_res.Param && not through_index
                              ) ->
                        Some (`Immutable_binding id.name)
                    | _ -> None)
                | _ -> None
              in
              match readonly_place false place with
              | Some `Immutable_slice ->
                  error ctx "E0307" span
                    "assignment through an immutable slice is not allowed"
              | Some `Str ->
                  error ctx "E0307" span
                    "assignment through a str is not allowed"
              | Some (`Immutable_binding name) ->
                  error ctx "E0307" span
                    (match place.edesc with
                    | Ast.Expr_field _ ->
                        "field assignment on immutable binding `" ^ name ^ "`"
                    | _ ->
                        "index assignment through immutable binding `" ^ name
                        ^ "` requires a var binding")
              | None -> ()));
          let hrhs = checker.expr ctx env ~expected:(Some hplace.ety) rhs in
          List.iter
            (invalidate_narrowing ctx env)
            (mutated_names
               {
                 Ast.bstmts =
                   [
                     {
                       Ast.sdesc = Ast.Stmt_assign (target, op, rhs);
                       sspan = span;
                       sdocs = [];
                     };
                   ];
                 bspan = span;
               });
          if op = Ast.Assign then
            Typeck_expr.check_assignable ctx rhs.espan hrhs.ety hplace.ety
              "assignment"
          else (
            if
              hplace.ety <> Hir.Ty_invalid
              && not
                   (T.is_numeric hplace.ety || T.is_int hplace.ety
                   ||
                   match hplace.ety with
                   | Hir.Ty_vec (lane, _) -> T.is_numeric lane
                   | _ -> false)
            then
              error ctx "E0305" span "compound assignment needs a numeric place";
            Typeck_expr.check_assignable ctx rhs.espan hrhs.ety hplace.ety
              "compound assignment");
          ( ctx,
            env,
            [ one (Hir.Stmt_assign (Hir.Target_expr hplace, op, hrhs)) ] ))
