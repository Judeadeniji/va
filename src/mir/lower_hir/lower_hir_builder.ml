open Va_base
open Va_hir

type defer_entry = {
  did : int;
  dexpr : Hir.expr;
  derr : bool;
  ddepth : int;
  dcaptures : (string * Mir.slot) list;
}

type loop_ctx = {
  llabel : string option;
  lbreak : int;
  lcontinue : int;
  ldefer_count : int;
  lbreak_ty : Hir.ty;
}

type block_builder = {
  bid : int;
  bname : string;
  bparams : Mir.value list;
  mutable binstrs_rev : Mir.instr list;
  mutable bterm : Mir.terminator option;
}

type ops = {
  expr : state -> Hir.expr -> Mir.value;
  block_value : state -> Hir.block -> Mir.value;
  lift_closure :
    state ->
    Hir.fn_ty ->
    (string * Hir.ty * bool) list ->
    (string * Hir.ty) list ->
    Hir.block ->
    Span.t ->
    string;
  control : state -> Hir.expr -> Mir.value;
}

and state = {
  target : Target.t;
  mutable next_vid : int;
  mutable next_bid : int;
  mutable next_sid : int;
  mutable next_did : int;
  mutable blocks_rev : block_builder list;
  mutable current : block_builder;
  mutable scopes : (string * Mir.slot) list list;
  mutable depth : int;
  mutable defers : defer_entry list;
  mutable loops : loop_ctx list;
  mutable slots_rev : Mir.slot list;
  mutable lifted_rev : Mir.fn list;
  mutable closure_count : int;
  mutable next_closure_scope : bool;
  fn_name : string;
  ret_ty : Hir.ty;
  decls : Mir.type_decl list;
  fn_names : string list;
  global_names : string list;
  mutable unwind_cache : (int list * int) list;
  mutable ops_ref : ops option;
}

let fresh_value st name ty span prov =
  let vid = st.next_vid in
  st.next_vid <- vid + 1;
  { Mir.vid; vname = name; vty = ty; vspan = span; vprov = prov }

let new_block st name params =
  let bid = st.next_bid in
  st.next_bid <- bid + 1;
  let b =
    { bid; bname = name; bparams = params; binstrs_rev = []; bterm = None }
  in
  st.blocks_rev <- b :: st.blocks_rev;
  b

let create ~target ~ret_ty ~fn_names ~global_names ?(decls = [])
    ?(fn_name = "main") () =
  let st =
    {
      target;
      next_vid = 0;
      next_bid = 0;
      next_sid = 0;
      next_did = 0;
      blocks_rev = [];
      current =
        {
          bid = -1;
          bname = "placeholder";
          bparams = [];
          binstrs_rev = [];
          bterm = None;
        };
      scopes = [ [] ];
      depth = 0;
      defers = [];
      loops = [];
      slots_rev = [];
      lifted_rev = [];
      closure_count = 0;
      next_closure_scope = false;
      fn_name;
      ret_ty;
      decls;
      fn_names;
      global_names;
      unwind_cache = [];
      ops_ref = None;
    }
  in
  st

let switch_to st b = st.current <- b
let current_id st = st.current.bid
let is_terminated st = Option.is_some st.current.bterm

let ensure_open st _span =
  if is_terminated st then switch_to st (new_block st "dead" [])

let panics = function
  | Mir.Call _ | Mir.Bounds_check _ | Mir.Utf8_boundary_check _
  | Mir.Unwrap_optional _ | Mir.Load_ptr _ | Mir.Store_ptr _ | Mir.Asm _ ->
      true
  | Mir.Binary (_, _, _, checked) -> checked
  | Mir.Intrinsic
      ( ("vec_load" | "vec_store" | "reduce_add" | "reduce_mul" | "int_cast"),
        _,
        _,
        _ ) ->
      true
  | Mir.Unary (Va_syntax.Ast.Neg, v) -> (
      match v.Mir.vty with
      | Hir.Ty_vec (Hir.Ty_int width, _) | Hir.Ty_int width -> (
          match width with
          | Hir.I8 | Hir.I16 | Hir.I32 | Hir.I64 | Hir.Isize -> true
          | Hir.U8 | Hir.U16 | Hir.U32 | Hir.U64 | Hir.Usize -> false)
      | _ -> false)
  | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Load _
  | Mir.Store _ | Mir.Addr_of _ | Mir.Field_addr _ | Mir.Index_addr _
  | Mir.Unary _ | Mir.Intrinsic _ | Mir.Convert _ | Mir.Aggregate _
  | Mir.Extract _ | Mir.Make_optional _ | Mir.Make_error_union _
  | Mir.Is_error _ | Mir.Unwrap_error _ | Mir.Is_null _ | Mir.Make_slice _
  | Mir.Slice_len _ | Mir.Make_range _ | Mir.Closure _ | Mir.Global_ref _
  | Mir.Fn_ref _ | Mir.Fn_value _ | Mir.Discriminant _ | Mir.Defer_mark _ ->
      false

let push_scope st =
  st.depth <- st.depth + 1;
  st.scopes <- [] :: st.scopes

let pop_scope st =
  st.depth <- st.depth - 1;
  match st.scopes with
  | _ :: rest -> st.scopes <- rest
  | [] -> st.scopes <- [ [] ]

let bind st name slot =
  match st.scopes with
  | scope :: rest -> st.scopes <- ((name, slot) :: scope) :: rest
  | [] -> st.scopes <- [ [ (name, slot) ] ]

(* Flow-checking marker only: a by-reference defer capture has no
   snapshot store to mark its obligation as scheduled, and the
   cleanup body is the scheduled finish itself. *)
let emit_defer_mark st slot mark span =
  ensure_open st span;
  st.current.binstrs_rev <-
    {
      Mir.iresult = None;
      idesc = Mir.Defer_mark (slot, mark);
      ispan = span;
      iunwind = None;
    }
    :: st.current.binstrs_rev

let rec cleanup_then ops st ~error ~entries term span =
  (* Already diverging (a [never] expression terminated the block):
     defers run through the panic unwind edge, and emitting them
     here would put them in a dead block that flow analysis then
     flags as unreachable user code. *)
  if is_terminated st then ()
  else
    let saved_defers = st.defers in
    let rec go = function
      | [] -> terminate st term span
      | entry :: rest ->
          if entry.derr && not error then go rest
          else (
            st.defers <- rest;
            push_scope st;
            List.iter (fun (n, slot) -> bind st n slot) entry.dcaptures;
            List.iter
              (fun (_, slot) ->
                emit_defer_mark st slot Mir.Defer_cleanup entry.dexpr.Hir.espan)
              entry.dcaptures;
            ignore (ops.expr st entry.dexpr);
            pop_scope st;
            if is_terminated st then ensure_open st span;
            go rest)
    in
    go entries;
    st.defers <- saved_defers

and terminate st desc span =
  if not (is_terminated st) then
    st.current.bterm <- Some { Mir.tdesc = desc; tspan = span }

and unwind_target ops st =
  match List.filter (fun e -> not e.derr) st.defers with
  | [] -> None
  | _ -> (
      match st.defers with
      | [] -> None
      | entries -> (
          let key = List.map (fun e -> e.did) entries in
          match List.assoc_opt key st.unwind_cache with
          | Some bid -> Some bid
          | None ->
              let saved = st.current in
              let cleanup = new_block st "unwind" [] in
              st.unwind_cache <- (key, cleanup.bid) :: st.unwind_cache;
              switch_to st cleanup;
              (* Panic unwind runs defers, not errdefers (D-CTL-6 names
             error exits for errdefer; panic case is unspecified). *)
              cleanup_then ops st ~error:false ~entries Mir.Resume_panic
                Span.dummy;
              switch_to st saved;
              Some cleanup.bid))

let set_unwind_ops st ops = st.ops_ref <- Some ops

let emit_instr st result desc span =
  ensure_open st span;
  let iunwind =
    if panics desc then
      match st.ops_ref with Some ops -> unwind_target ops st | None -> None
    else None
  in
  st.current.binstrs_rev <-
    { Mir.iresult = result; idesc = desc; ispan = span; iunwind }
    :: st.current.binstrs_rev

let emit st desc span = emit_instr st None desc span

let emit_value st name ty prov desc span =
  let v = fresh_value st name ty span prov in
  emit_instr st (Some v) desc span;
  v

let jump_to st b args span = terminate st (Mir.Jump (b.bid, args)) span

let lookup st name =
  let rec go = function
    | [] -> None
    | scope :: rest -> (
        match List.assoc_opt name scope with
        | Some _ as hit -> hit
        | None -> go rest)
  in
  go st.scopes

let new_slot st name ty span =
  let sid = st.next_sid in
  st.next_sid <- sid + 1;
  let slot =
    { Mir.sid; sname = name; sty = ty; sspan = span; sdepth = st.depth }
  in
  st.slots_rev <- slot :: st.slots_rev;
  emit st (Mir.Alloca slot) span;
  slot

(* Defer capture (user ruling 2026-12-28): variables read but not
   assigned in the defer body are copied at registration, so loop
   variables keep their per-iteration value and later shadowing cannot
   hijack the defer. Assigned variables resolve at exit so writes
   persist. A variable the body writes through also resolves at exit:
   assignment to a place rooted at it, taking its address, or a method
   call whose receiver is taken by pointer, as in [xs.deinit()] where
   [deinit] takes [*List]. The address is the binding itself, so the
   deferred call finishes the binding's current state, including
   growth after registration, instead of a stale copy of the empty
   container. Plain reads keep the registration snapshot: deferring
   [free_slice(xs)] frees the slice header as it was at registration. *)
let defer_captures expr =
  let reads = ref [] in
  let byref = ref [] in
  let bound = ref [] in
  let rec place_root (e : Hir.expr) =
    match e.Hir.edesc with
    | Hir.Expr_name [ n ] -> Some n
    | Hir.Expr_field (base, _)
    | Hir.Expr_tuple_index (base, _)
    | Hir.Expr_index (base, _)
    | Hir.Expr_slice (base, _, _, _)
    | Hir.Expr_unwrap_optional base ->
        place_root base
    | _ -> None
  in
  let mark_byref e =
    match place_root e with Some n -> byref := n :: !byref | None -> ()
  in
  let rec pat_names (p : Hir.pattern) =
    match p.Hir.pdesc with
    | Hir.Pat_name n -> bound := n :: !bound
    | Hir.Pat_tuple ps -> List.iter pat_names ps
    | Hir.Pat_record (_, fs) -> List.iter (fun (_, p) -> pat_names p) fs
    | Hir.Pat_wildcard | Hir.Pat_literal _ | Hir.Pat_range _ | Hir.Pat_path _
    | Hir.Pat_type _ | Hir.Pat_invalid ->
        ()
  and walk_expr (e : Hir.expr) =
    match e.Hir.edesc with
    | Hir.Expr_name [ n ] -> reads := n :: !reads
    | Hir.Expr_name _ | Hir.Expr_literal _ | Hir.Expr_null
    | Hir.Expr_dot_shorthand _ | Hir.Expr_type _ | Hir.Expr_unreachable
    | Hir.Expr_invalid ->
        ()
    | Hir.Expr_unary (Va_syntax.Ast.Addr, a) ->
        mark_byref a;
        walk_expr a
    | Hir.Expr_unary (_, a)
    | Hir.Expr_field (a, _)
    | Hir.Expr_tuple_index (a, _)
    | Hir.Expr_propagate a
    | Hir.Expr_unwrap_optional a ->
        walk_expr a
    | Hir.Expr_binary (_, a, b) | Hir.Expr_index (a, b) ->
        walk_expr a;
        walk_expr b
    | Hir.Expr_range (a, b, _) ->
        Option.iter walk_expr a;
        Option.iter walk_expr b
    | Hir.Expr_slice (base, a, b, _) ->
        walk_expr base;
        Option.iter walk_expr a;
        Option.iter walk_expr b
    | Hir.Expr_call (kind, callee, args) ->
        (match (kind, callee.Hir.edesc, callee.Hir.ety) with
        | Hir.Call_method, Hir.Expr_field (receiver, _), Hir.Ty_fn fn_ty -> (
            match fn_ty.Hir.params with
            | (Some "self", Hir.Ty_pointer _, _) :: _
              when match receiver.Hir.ety with
                   | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ -> false
                   | _ -> true ->
                mark_byref receiver
            | _ -> ())
        | _ -> ());
        walk_expr callee;
        List.iter (fun (a : Hir.arg) -> walk_expr a.Hir.aexpr) args
    | Hir.Expr_list es -> List.iter walk_expr es
    | Hir.Expr_record (_, fs) -> List.iter (fun (_, e) -> walk_expr e) fs
    | Hir.Expr_block b | Hir.Expr_unsafe b | Hir.Expr_comptime b -> walk_block b
    | Hir.Expr_if (cond, capture, then_b, else_b, _) -> (
        walk_expr cond;
        Option.iter (fun n -> bound := n :: !bound) capture;
        walk_block then_b;
        match else_b with
        | Some (Hir.Else_block b) -> walk_block b
        | Some (Hir.Else_if e) -> walk_expr e
        | None -> ())
    | Hir.Expr_switch (scrut, arms) ->
        walk_expr scrut;
        List.iter
          (fun (arm : Hir.arm) ->
            List.iter (fun (_, n, _) -> bound := n :: !bound) arm.Hir.apayload;
            Option.iter walk_expr arm.Hir.aguard;
            walk_block arm.Hir.abody)
          arms
    | Hir.Expr_while (_, cond, capture, body) ->
        walk_expr cond;
        Option.iter (fun n -> bound := n :: !bound) capture;
        walk_block body
    | Hir.Expr_closure (_, params, _captures, body) ->
        (* Captured names are reads of the outer binding, so they take
           part in defer capture; only parameters are bound here. *)
        List.iter (fun (n, _, _) -> bound := n :: !bound) params;
        walk_block body
    | Hir.Expr_intrinsic (_, _, _, args) -> List.iter walk_expr args
    | Hir.Expr_asm (_, operands) ->
        List.iter (fun (e, _) -> walk_expr e) operands
  and walk_block (b : Hir.block) = List.iter walk_stmt b.Hir.bstmts
  and walk_stmt (stmt : Hir.stmt) =
    match stmt.Hir.sdesc with
    | Hir.Stmt_decl item -> (
        match item.Hir.idesc with
        | Hir.Item_binding { bpattern; binit; _ } ->
            Option.iter walk_expr binit;
            pat_names bpattern
        | Hir.Item_fn _ | Hir.Item_struct _ | Hir.Item_enum _
        | Hir.Item_type_alias _ | Hir.Item_test _ | Hir.Item_pruned
        | Hir.Item_invalid ->
            ())
    | Hir.Stmt_expr e | Hir.Stmt_defer e | Hir.Stmt_errdefer e -> walk_expr e
    | Hir.Stmt_assign (target, _, rhs) ->
        (match target with
        | Hir.Target_expr e ->
            mark_byref e;
            walk_expr e
        | Hir.Target_pattern p -> pat_names p);
        walk_expr rhs
    | Hir.Stmt_return e | Hir.Stmt_break (_, e) -> Option.iter walk_expr e
    | Hir.Stmt_continue _ | Hir.Stmt_invalid -> ()
    | Hir.Stmt_for (_, pat, iter, body) ->
        walk_expr iter;
        pat_names pat;
        walk_block body
  in
  walk_expr expr;
  let byref =
    List.filter (fun n -> not (List.mem n !bound)) !byref
    |> List.sort_uniq compare
  in
  let snapshot =
    List.filter
      (fun n -> (not (List.mem n byref)) && not (List.mem n !bound))
      !reads
    |> List.sort_uniq compare
  in
  (snapshot, byref)

let register_defer st expr is_err =
  let did = st.next_did in
  st.next_did <- did + 1;
  let snapshot, byref = defer_captures expr in
  let resolve name =
    if List.mem name st.fn_names || List.mem name st.global_names then None
    else lookup st name
  in
  let dcaptures =
    List.filter_map
      (fun name ->
        match resolve name with
        | None -> None
        | Some slot when Mir.is_allocator_owner_ty slot.Mir.sty ->
            (* Allocator owners resolve at exit even for plain reads:
               a deferred or errdeferred [deinit()] must finish the
               owner's current state, including chunks and records
               allocated through views after the defer was scheduled.
               A snapshot copy would go stale and leak or double-free
               the difference. *)
            emit_defer_mark st slot
              (if is_err then Mir.Errdefer_register else Mir.Defer_register)
              expr.Hir.espan;
            Some (name, slot)
        | Some slot ->
            let copy =
              new_slot st
                (name ^ if is_err then ".errdefer" else ".defer")
                slot.Mir.sty expr.Hir.espan
            in
            let value =
              emit_value st name slot.Mir.sty Mir.Prov_unknown (Mir.Load slot)
                expr.Hir.espan
            in
            emit st (Mir.Store (copy, value)) expr.Hir.espan;
            Some (name, copy))
      snapshot
    @ List.filter_map
        (fun name ->
          (* Written-through variables bind to the origin slot, so the
             body runs against the binding's current state at exit and
             writes through it persist. No snapshot store is emitted,
             so flow checking sees a deferred finish at the exits
             where the body runs, exactly as for allocator owners. *)
          match resolve name with
          | None -> None
          | Some slot ->
              emit_defer_mark st slot
                (if is_err then Mir.Errdefer_register else Mir.Defer_register)
                expr.Hir.espan;
              Some (name, slot))
        byref
  in
  st.defers <-
    { did; dexpr = expr; derr = is_err; ddepth = st.depth; dcaptures }
    :: st.defers

let defer_snapshot st = st.defers

(* A value built by [Make_error_union] in the current block has a
   statically known form: [Some true] is the error form, [Some
   false] the success form. Return and block-exit lowering use it
   to run errdefer cleanup only on the edge that can happen, so
   flow checking does not see a deferred finish on an impossible
   path. *)
let static_error_form st (v : Mir.value) =
  List.find_map
    (fun instr ->
      match (instr.Mir.iresult, instr.Mir.idesc) with
      | Some result, Mir.Make_error_union (_, is_error)
        when result.Mir.vid = v.Mir.vid ->
          Some is_error
      | _ -> None)
    st.current.binstrs_rev

let finish_blocks st =
  List.rev_map
    (fun b ->
      {
        Mir.bid = b.bid;
        bname = b.bname;
        bparams = b.bparams;
        binstrs = List.rev b.binstrs_rev;
        bterm =
          (match b.bterm with
          | Some t -> t
          | None -> { Mir.tdesc = Mir.Resume_panic; tspan = Span.dummy });
      })
    st.blocks_rev

let finish_slots st = List.rev st.slots_rev
