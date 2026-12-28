open Va_base
open Va_hir

type defer_entry = { did : int; dexpr : Hir.expr; derr : bool; ddepth : int }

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
    (string * Hir.ty) list ->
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
  ret_ty : Hir.ty;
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

let create ~target ~ret_ty ~fn_names ~global_names =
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
      ret_ty;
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
  | Mir.Call _ | Mir.Bounds_check _ | Mir.Unwrap_optional _ | Mir.Load_ptr _
  | Mir.Store_ptr _ | Mir.Asm _ ->
      true
  | Mir.Binary (_, _, _, checked) -> checked
  | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Load _
  | Mir.Store _ | Mir.Addr_of _ | Mir.Field_addr _ | Mir.Index_addr _
  | Mir.Unary _ | Mir.Intrinsic _ | Mir.Convert _ | Mir.Aggregate _
  | Mir.Extract _ | Mir.Make_optional _ | Mir.Make_error_union _
  | Mir.Is_error _ | Mir.Unwrap_error _ | Mir.Is_null _ | Mir.Make_slice _
  | Mir.Slice_len _ | Mir.Make_range _ | Mir.Closure _ | Mir.Global_ref _
  | Mir.Fn_ref _ | Mir.Discriminant _ ->
      false

let rec cleanup_then ops st ~error ~entries term span =
  let saved_defers = st.defers in
  let rec go = function
    | [] -> terminate st term span
    | entry :: rest ->
        if entry.derr && not error then go rest
        else (
          st.defers <- rest;
          ignore (ops.expr st entry.dexpr);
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

let register_defer st expr is_err =
  let did = st.next_did in
  st.next_did <- did + 1;
  st.defers <-
    { did; dexpr = expr; derr = is_err; ddepth = st.depth } :: st.defers

let defer_snapshot st = st.defers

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
