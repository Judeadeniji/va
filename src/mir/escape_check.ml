open Va_base
open Va_hir
module IntMap = Map.Make (Int)

(* Dataflow state keyed by slot/value id. Maps, not association
   lists: set/join/equality on lists made escape checking quadratic
   in function size, which dominated MIR time on stdlib modules. *)
type state = {
  slots : Mir.provenance IntMap.t;
  values : Mir.provenance IntMap.t;
  addr_slots : int IntMap.t;
  slot_addr : int IntMap.t;
  fn_ids : string list IntMap.t;
  slot_fn : string list IntMap.t;
  scope_depth : int;
}

let empty_state =
  {
    slots = IntMap.empty;
    values = IntMap.empty;
    addr_slots = IntMap.empty;
    slot_addr = IntMap.empty;
    fn_ids = IntMap.empty;
    slot_fn = IntMap.empty;
    scope_depth = 0;
  }

let join_prov a b =
  match (a, b) with
  | Mir.Prov_frame (_, d1), Mir.Prov_frame (_, d2) -> if d1 >= d2 then a else b
  | (Mir.Prov_frame _ as p), _ -> p
  | _, (Mir.Prov_frame _ as p) -> p
  | Mir.Prov_backdrop_stack d1, Mir.Prov_backdrop_stack d2 ->
      Mir.Prov_backdrop_stack (max d1 d2)
  | (Mir.Prov_backdrop_stack _ as p), _ -> p
  | _, (Mir.Prov_backdrop_stack _ as p) -> p
  | Mir.Prov_static, _ -> Mir.Prov_static
  | _, Mir.Prov_static -> Mir.Prov_static
  | Mir.Prov_unknown, Mir.Prov_unknown -> Mir.Prov_unknown

let slot_prov st sid =
  Option.value (IntMap.find_opt sid st.slots) ~default:Mir.Prov_unknown

let value_prov st v =
  match IntMap.find_opt v.Mir.vid st.values with
  | Some p -> p
  | None -> v.Mir.vprov

let set_slot st sid p = { st with slots = IntMap.add sid p st.slots }
let set_value st v p = { st with values = IntMap.add v.Mir.vid p st.values }

let join_state a b =
  let join_prov_map ma mb =
    IntMap.merge
      (fun _ pa pb ->
        match (pa, pb) with
        | Some x, Some y -> Some (join_prov x y)
        | Some x, None -> Some x
        | None, Some y -> Some y
        | None, None -> None)
      ma mb
  in
  let join_pair_map ma mb =
    IntMap.merge
      (fun _ pa pb ->
        match (pa, pb) with
        | Some x, Some y when x = y -> Some x
        | Some _, Some _ | Some _, None | None, Some _ | None, None -> None)
      ma mb
  in
  {
    slots = join_prov_map a.slots b.slots;
    values = join_prov_map a.values b.values;
    addr_slots = join_pair_map a.addr_slots b.addr_slots;
    slot_addr = join_pair_map a.slot_addr b.slot_addr;
    fn_ids = join_pair_map a.fn_ids b.fn_ids;
    slot_fn = join_pair_map a.slot_fn b.slot_fn;
    scope_depth = min a.scope_depth b.scope_depth;
  }

let state_equal a b =
  IntMap.equal ( = ) a.slots b.slots
  && IntMap.equal ( = ) a.values b.values
  && IntMap.equal ( = ) a.addr_slots b.addr_slots
  && IntMap.equal ( = ) a.slot_addr b.slot_addr
  && IntMap.equal ( = ) a.fn_ids b.fn_ids
  && IntMap.equal ( = ) a.slot_fn b.slot_fn
  && a.scope_depth = b.scope_depth

let diag code span message = Diagnostic.error ~code ~span message

type ctx = {
  fn_refs : string list IntMap.t;
  closure_captures : Mir.value list IntMap.t;
  synchronized : string list list;
  decls : Mir.type_decl list;
  collect : bool;
  mutable diags : Diagnostic.t list;
  (* Interprocedural summary: fn name -> parameter indices whose
     provenance may flow into the return value. *)
  summaries : int list Escape_summary.summaries;
  out_summaries : (int * int) list Escape_summary.summaries;
  global_summaries : int list Escape_summary.summaries;
  unknown_summaries : int list Escape_summary.summaries;
}

let report ctx d = if ctx.collect then ctx.diags <- d :: ctx.diags

let escape_diag ctx span prov sink =
  match prov with
  | Mir.Prov_frame (name, _) ->
      report ctx
        (diag "E0510" span
           (Printf.sprintf
              "`%s` points into the current function call and cannot escape \
               via %s, because it would dangle after the function returns. \
               Return a copy, or allocate it somewhere that lives longer"
              name sink))
  | Mir.Prov_backdrop_stack _ ->
      report ctx
        (diag "E0511" span
           (Printf.sprintf
              "this cancellation scope belongs to the current function call \
               and cannot escape via %s. Only `thread.scope` children may \
               receive it; for `thread.spawn`, create it with an allocator \
               instead"
              sink))
  | Mir.Prov_unknown | Mir.Prov_static -> ()

let prov_depth = function
  | Mir.Prov_frame (_, depth) -> Some depth
  | Mir.Prov_backdrop_stack depth -> Some depth
  | Mir.Prov_unknown | Mir.Prov_static -> None

let rec may_ref = function
  | Hir.Ty_slice _ | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
  | Hir.Ty_sentinel_pointer _ | Hir.Ty_named _ | Hir.Ty_join_handle _
  | Hir.Ty_fn _ ->
      true
  | Hir.Ty_optional t | Hir.Ty_array (_, t) | Hir.Ty_vec (t, _) -> may_ref t
  | Hir.Ty_tuple ts -> List.exists may_ref ts
  | Hir.Ty_range t -> may_ref t
  | Hir.Ty_record fields -> List.exists (fun (_, t, _) -> may_ref t) fields
  | Hir.Ty_error_union (t, _) -> may_ref t
  | Hir.Ty_union ts -> List.exists may_ref ts
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let result_prov ctx st instr result =
  if Mir.is_move_crossable_ty_in ctx.decls ctx.synchronized result.Mir.vty then
    (* Scalars and synchronized handles move by copy; they carry no
       frame provenance even when produced from frame values (an
       allocator argument, a captured clone). *)
    Mir.Prov_unknown
  else
    match instr.Mir.idesc with
    | Mir.Load slot ->
        if may_ref result.Mir.vty then slot_prov st slot.Mir.sid
        else result.Mir.vprov
    | Mir.Extract (v, _) ->
        if may_ref result.Mir.vty then
          join_prov result.Mir.vprov (value_prov st v)
        else result.Mir.vprov
    | Mir.Aggregate (_, vs) ->
        if not (may_ref result.Mir.vty) then result.Mir.vprov
        else
          List.fold_left
            (fun acc v -> join_prov acc (value_prov st v))
            result.Mir.vprov vs
    | Mir.Make_optional (Some v)
    | Mir.Make_error_union (v, _)
    | Mir.Unwrap_error v
    | Mir.Unwrap_optional v
    | Mir.Convert (v, _) ->
        if may_ref result.Mir.vty then
          join_prov result.Mir.vprov (value_prov st v)
        else result.Mir.vprov
    | Mir.Closure (_, captures) ->
        List.fold_left
          (fun acc capture ->
            if may_ref capture.Mir.vty then
              join_prov acc (value_prov st capture)
            else acc)
          result.Mir.vprov captures
    | Mir.Make_slice (base, _, _)
    | Mir.Index_addr (base, _)
    | Mir.Field_addr (base, _) ->
        join_prov result.Mir.vprov (value_prov st base)
    | Mir.Load_ptr addr -> (
        if not (may_ref result.Mir.vty) then result.Mir.vprov
        else
          match IntMap.find_opt addr.Mir.vid st.addr_slots with
          | Some sid -> join_prov (slot_prov st sid) (value_prov st addr)
          | None -> join_prov result.Mir.vprov (value_prov st addr))
    | Mir.Call (callee, args, _) -> (
        if not (may_ref result.Mir.vty) then result.Mir.vprov
        else
          let path =
            match IntMap.find_opt callee.Mir.vid st.fn_ids with
            | Some p -> p
            | None ->
                Option.value
                  (IntMap.find_opt callee.Mir.vid ctx.fn_refs)
                  ~default:[ callee.Mir.vname ]
          in
          if path = [ "thread"; "spawn" ] then
            (* The JoinHandle is fresh; the child's captures do not flow
             into it. Capture escape is checked at the spawn call. *)
            result.Mir.vprov
          else
            match
              (* Imported non-generic mem helpers are not in this
             module's summaries; allocation results are fresh. *)
              if
                List.exists
                  (fun seg -> Escape_summary.is_mem_allocation_name seg)
                  path
                && match path with [ "mem"; _ ] | [ _ ] -> true | _ -> false
              then Some []
              else Escape_summary.lookup_summary ctx.summaries path
            with
            | Some sources ->
                (* Summary precision: only listed arguments flow to result. *)
                List.fold_left
                  (fun acc (i, arg) ->
                    if List.mem i sources then join_prov acc (value_prov st arg)
                    else acc)
                  result.Mir.vprov
                  (List.mapi (fun i arg -> (i, arg)) args)
            | None ->
                (* Unknown callee: result inherits join of every argument
               provenance (collections .view()/.as_str(), D-MEM-14). *)
                List.fold_left
                  (fun acc arg -> join_prov acc (value_prov st arg))
                  result.Mir.vprov args)
    | _ -> result.Mir.vprov

let transfer_instr ctx st (instr : Mir.instr) =
  let span = instr.Mir.ispan in
  let st =
    match instr.Mir.idesc with
    | Mir.Store (slot, v) ->
        let st =
          let st =
            match IntMap.find_opt v.Mir.vid st.addr_slots with
            | Some sid ->
                { st with slot_addr = IntMap.add slot.Mir.sid sid st.slot_addr }
            | None ->
                { st with slot_addr = IntMap.remove slot.Mir.sid st.slot_addr }
          in
          match
            match IntMap.find_opt v.Mir.vid st.fn_ids with
            | Some _ as p -> p
            | None -> IntMap.find_opt v.Mir.vid ctx.fn_refs
          with
          | Some path ->
              { st with slot_fn = IntMap.add slot.Mir.sid path st.slot_fn }
          | None -> { st with slot_fn = IntMap.remove slot.Mir.sid st.slot_fn }
        in
        let prov = value_prov st v in
        (match prov_depth prov with
        | Some depth
          when depth > slot.Mir.sdepth
               && not
                    (match prov with
                    | Mir.Prov_frame (name, _) ->
                        name = "callback place:" ^ slot.Mir.sname
                    | _ -> false) ->
            escape_diag ctx span prov
              ("assignment to outer-frame variable `" ^ slot.Mir.sname ^ "`")
        | Some _ | None -> ());
        set_slot st slot.Mir.sid prov
    | Mir.Store_ptr (addr, v) -> (
        let prov = value_prov st v in
        let addr_prov = value_prov st addr in
        (match (prov_depth prov, addr_prov) with
        | Some depth, Mir.Prov_frame (_, addr_depth) when addr_depth >= depth ->
            ()
        | Some _, _ -> escape_diag ctx span prov "store through pointer"
        | None, _ -> ());
        match IntMap.find_opt addr.Mir.vid st.addr_slots with
        | Some sid -> set_slot st sid (join_prov (slot_prov st sid) prov)
        | None -> st)
    | Mir.Call (callee, args, _) ->
        let path =
          match IntMap.find_opt callee.Mir.vid st.fn_ids with
          | Some p -> p
          | None ->
              Option.value
                (IntMap.find_opt callee.Mir.vid ctx.fn_refs)
                ~default:[ callee.Mir.vname ]
        in
        if path = [ "thread"; "spawn" ] then
          List.iter
            (fun arg ->
              (* Inside thread.scope the child is joined before the
                 scope ends, so a stack-linked backdrop may be passed. *)
              (match value_prov st arg with
              | Mir.Prov_backdrop_stack _ when st.scope_depth > 0 -> ()
              | Mir.Prov_frame ("closure", _) when st.scope_depth > 0 -> ()
              | Mir.Prov_frame ("closure", _)
                when match IntMap.find_opt arg.Mir.vid ctx.closure_captures with
                     | Some captures ->
                         List.for_all
                           (fun (c : Mir.value) ->
                             Mir.is_move_crossable_ty_in ctx.decls
                               ctx.synchronized c.Mir.vty)
                           captures
                     | None -> false ->
                  (* Move capture: every capture copies into the spawn
                     state block, so nothing points into this frame.
                     Capture already consumed must-consume handles. *)
                  ()
              | prov ->
                  escape_diag ctx span prov "unscoped thread.spawn capture");
              (* D-CON-6: mutable pointer/slice types cannot cross to
                 an unscoped spawn regardless of provenance. *)
              if Mir.has_mut_ref_ty_in ctx.decls ctx.synchronized arg.Mir.vty
              then
                report ctx
                  (diag "E0512" span
                     "mutable pointer/slice argument cannot be passed to \
                      unscoped thread.spawn"))
            args;
        (match Escape_summary.lookup_summary ctx.out_summaries path with
        | Some pairs ->
            List.iter
              (fun (src_i, out_i) ->
                match (List.nth_opt args src_i, List.nth_opt args out_i) with
                | Some src, Some out -> (
                    let prov = value_prov st src in
                    match prov_depth prov with
                    | Some depth -> (
                        match IntMap.find_opt out.Mir.vid st.addr_slots with
                        | Some sid -> (
                            ignore sid;
                            (* Out slot depth unknown here; reject frame
                               provenance stored through an out-parameter
                               unless the address itself is frame-local at
                               same-or-deeper depth. *)
                            let addr_prov = value_prov st out in
                            match addr_prov with
                            | Mir.Prov_frame (_, addr_depth)
                              when addr_depth >= depth ->
                                ()
                            | _ ->
                                escape_diag ctx span prov
                                  "store through an out-parameter")
                        | None ->
                            escape_diag ctx span prov
                              "store through an out-parameter")
                    | None -> ())
                | _ -> ())
              pairs
        | None -> ());
        (match Escape_summary.lookup_summary ctx.global_summaries path with
        | Some idxs ->
            List.iter
              (fun i ->
                match List.nth_opt args i with
                | Some arg ->
                    escape_diag ctx span (value_prov st arg)
                      "value stored in a module global by the callee"
                | None -> ())
              idxs
        | None -> ());
        (* Callback-bound place forwarded to a function value, extern,
           or unknown callee: not borrow-only, so it may be stashed. *)
        (let known =
           match IntMap.find_opt callee.Mir.vid ctx.fn_refs with
           | Some _ -> Escape_summary.lookup_summary ctx.unknown_summaries path
           | None -> None
         in
         List.iteri
           (fun i arg ->
             match value_prov st arg with
             | Mir.Prov_frame (name, _)
               when String.starts_with ~prefix:"callback place" name -> (
                 match known with
                 | Some idxs when not (List.mem i idxs) -> ()
                 | _ ->
                     escape_diag ctx span (value_prov st arg)
                       "passing it to a function the compiler cannot \
                        prove                         borrow-only")
             | _ -> ())
           args);
        if path = [ "thread"; "scope_enter" ] then
          { st with scope_depth = st.scope_depth + 1 }
        else if path = [ "thread"; "scope_exit" ] then
          { st with scope_depth = max 0 (st.scope_depth - 1) }
        else st
    | Mir.Closure _ -> st
    | _ -> st
  in
  match instr.Mir.iresult with
  | Some result -> (
      let st = set_value st result (result_prov ctx st instr result) in
      let track sid =
        { st with addr_slots = IntMap.add result.Mir.vid sid st.addr_slots }
      in
      let st =
        match instr.Mir.idesc with
        | Mir.Addr_of slot -> track slot.Mir.sid
        | Mir.Field_addr (base, _) | Mir.Index_addr (base, _) -> (
            match IntMap.find_opt base.Mir.vid st.addr_slots with
            | Some sid -> track sid
            | None -> st)
        | Mir.Load slot -> (
            match IntMap.find_opt slot.Mir.sid st.slot_addr with
            | Some sid -> track sid
            | None -> st)
        | Mir.Load_ptr addr -> (
            match IntMap.find_opt addr.Mir.vid st.addr_slots with
            | Some sid -> (
                match IntMap.find_opt sid st.slot_addr with
                | Some pointee -> track pointee
                | None -> st)
            | None -> st)
        | Mir.Extract (base, _) -> (
            match IntMap.find_opt base.Mir.vid st.addr_slots with
            | Some sid -> track sid
            | None -> st)
        | _ -> st
      in
      match instr.Mir.idesc with
      | Mir.Fn_ref path | Mir.Fn_value path ->
          { st with fn_ids = IntMap.add result.Mir.vid path st.fn_ids }
      | Mir.Load slot -> (
          match IntMap.find_opt slot.Mir.sid st.slot_fn with
          | Some path ->
              { st with fn_ids = IntMap.add result.Mir.vid path st.fn_ids }
          | None -> st)
      | _ -> st)
  | None -> st

let transfer_terminator ctx st term =
  (match term.Mir.tdesc with
  | Mir.Return (Some v) ->
      escape_diag ctx term.Mir.tspan (value_prov st v) "return value"
  | Mir.Return None
  | Mir.Jump _ | Mir.Branch _ | Mir.Switch _ | Mir.Trap _ | Mir.Resume_panic ->
      ());
  st

let check_fn decls synchronized summaries out_summaries global_summaries
    unknown_summaries scope_bodies (fn : Mir.fn) =
  let fn_refs =
    List.fold_left
      (fun acc block ->
        List.fold_left
          (fun acc instr ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | (Mir.Fn_ref path | Mir.Fn_value path), Some result ->
                IntMap.add result.Mir.vid path acc
            | _ -> acc)
          acc block.Mir.binstrs)
      IntMap.empty fn.Mir.fblocks
  in
  let closure_captures =
    List.fold_left
      (fun acc block ->
        List.fold_left
          (fun acc instr ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | Mir.Closure (_, captures), Some result ->
                IntMap.add result.Mir.vid captures acc
            | _ -> acc)
          acc block.Mir.binstrs)
      IntMap.empty fn.Mir.fblocks
  in
  let blocks_by_id =
    List.fold_left
      (fun acc b -> IntMap.add b.Mir.bid b acc)
      IntMap.empty fn.Mir.fblocks
  in
  let in_states = ref IntMap.empty in
  let get_in bid = IntMap.find_opt bid !in_states in
  let set_in bid s = in_states := IntMap.add bid s !in_states in
  let run_block collect block =
    let ctx =
      {
        fn_refs;
        closure_captures;
        synchronized;
        decls;
        collect;
        diags = [];
        summaries;
        out_summaries;
        global_summaries;
        unknown_summaries;
      }
    in
    let st = Option.value (get_in block.Mir.bid) ~default:empty_state in
    let unwind_edges = ref [] in
    let st =
      List.fold_left
        (fun acc instr ->
          (match instr.Mir.iunwind with
          | Some bid -> unwind_edges := (bid, acc) :: !unwind_edges
          | None -> ());
          transfer_instr ctx acc instr)
        st block.Mir.binstrs
    in
    let st = transfer_terminator ctx st block.Mir.bterm in
    (st, ctx.diags, !unwind_edges)
  in
  let propagate block out_state unwind_states =
    let edges =
      match block.Mir.bterm.Mir.tdesc with
      | Mir.Jump (bid, args) -> [ (bid, args) ]
      | Mir.Branch (_, t, targs, e, eargs) -> [ (t, targs); (e, eargs) ]
      | Mir.Switch (_, cases, default) ->
          List.map (fun (_, bid) -> (bid, [])) cases @ [ (default, []) ]
      | Mir.Return _ | Mir.Trap _ | Mir.Resume_panic -> []
    in
    let unwind_edges = List.map (fun (bid, _) -> (bid, [])) unwind_states in
    let unwind_by_id =
      List.fold_left
        (fun acc (bid, state) ->
          if IntMap.mem bid acc then acc else IntMap.add bid state acc)
        IntMap.empty unwind_states
    in
    List.fold_left
      (fun changed (bid, args) ->
        match IntMap.find_opt bid blocks_by_id with
        | None -> changed
        | Some succ -> (
            let base_state =
              match IntMap.find_opt bid unwind_by_id with
              | Some s when args = [] -> s
              | _ -> out_state
            in
            let edge =
              if List.length args = List.length succ.Mir.bparams then
                List.fold_left2
                  (fun acc arg param ->
                    let acc = set_value acc param (value_prov acc arg) in
                    let acc =
                      match IntMap.find_opt arg.Mir.vid acc.addr_slots with
                      | Some sid ->
                          {
                            acc with
                            addr_slots =
                              IntMap.add param.Mir.vid sid acc.addr_slots;
                          }
                      | None -> acc
                    in
                    match IntMap.find_opt arg.Mir.vid acc.fn_ids with
                    | Some path ->
                        {
                          acc with
                          fn_ids = IntMap.add param.Mir.vid path acc.fn_ids;
                        }
                    | None -> acc)
                  base_state args succ.Mir.bparams
              else base_state
            in
            match get_in bid with
            | None ->
                set_in bid edge;
                true
            | Some old ->
                let joined = join_state old edge in
                if state_equal old joined then changed
                else (
                  set_in bid joined;
                  true)))
      false (edges @ unwind_edges)
  in
  (match fn.Mir.fblocks with
  | entry :: _ ->
      set_in entry.Mir.bid
        {
          empty_state with
          scope_depth = (if List.mem fn.Mir.fname scope_bodies then 1 else 0);
        }
  | [] -> ());
  let rec iterate rounds =
    if rounds > 200 then ()
    else
      let changed =
        List.fold_left
          (fun acc block ->
            match get_in block.Mir.bid with
            | None -> acc
            | Some _ ->
                let out_state, _, unwind = run_block false block in
                propagate block out_state unwind || acc)
          false fn.Mir.fblocks
      in
      if changed then iterate (rounds + 1)
  in
  iterate 0;
  List.concat_map
    (fun block ->
      match get_in block.Mir.bid with
      | None -> []
      | Some _ ->
          let _, d, _ = run_block true block in
          d)
    fn.Mir.fblocks

(* Return-provenance summary: which parameter indices may flow into the
   return value. Symbolic source sets propagated to a fixpoint over the
   module so summaries compose through intermediate functions. *)
let check _target (m : Mir.module_) =
  (* Generic instantiations carry a [$hash$type] suffix; summaries
     are keyed by the plain qualified name call sites resolve to. *)
  let summary_key (fn : Mir.fn) =
    match String.index_opt fn.Mir.fname '$' with
    | Some i -> String.sub fn.Mir.fname 0 i
    | None -> fn.Mir.fname
  in
  let summaries =
    let rec fixpoint rounds current =
      if rounds <= 0 then current
      else
        let indexed = Escape_summary.summaries_of_list current in
        let next =
          List.map
            (fun (fn : Mir.fn) ->
              (summary_key fn, Escape_summary.summary_of m.Mir.mdecls indexed fn))
            m.Mir.mfns
        in
        if next = current then current else fixpoint (rounds - 1) next
    in
    Escape_summary.summaries_of_list
      (fixpoint 8
         (List.map (fun (fn : Mir.fn) -> (summary_key fn, [])) m.Mir.mfns))
  in
  let fixpoint_summaries compute =
    let rec go rounds current =
      if rounds <= 0 then current
      else
        let indexed = Escape_summary.summaries_of_list current in
        let next =
          List.map
            (fun (fn : Mir.fn) -> (summary_key fn, compute indexed fn))
            m.Mir.mfns
        in
        if next = current then current else go (rounds - 1) next
    in
    Escape_summary.summaries_of_list
      (go 8 (List.map (fun (fn : Mir.fn) -> (summary_key fn, [])) m.Mir.mfns))
  in
  let out_summaries =
    fixpoint_summaries (fun current fn ->
        Escape_summary.out_summary_of m.Mir.mdecls current fn)
  in
  let scope_bodies =
    List.concat_map
      (fun (fn : Mir.fn) ->
        let closure_names, fn_refs =
          List.fold_left
            (fun (closures, refs) (block : Mir.block) ->
              List.fold_left
                (fun (closures, refs) (instr : Mir.instr) ->
                  match (instr.Mir.idesc, instr.Mir.iresult) with
                  | Mir.Closure (name, _), Some result ->
                      (IntMap.add result.Mir.vid name closures, refs)
                  | (Mir.Fn_ref path | Mir.Fn_value path), Some result ->
                      ( IntMap.add result.Mir.vid (String.concat "." path)
                          closures,
                        IntMap.add result.Mir.vid path refs )
                  | _ -> (closures, refs))
                (closures, refs) block.Mir.binstrs)
            (IntMap.empty, IntMap.empty)
            fn.Mir.fblocks
        in
        List.concat_map
          (fun (block : Mir.block) ->
            List.filter_map
              (fun (instr : Mir.instr) ->
                match instr.Mir.idesc with
                | Mir.Call (callee, arg :: _, _)
                  when IntMap.find_opt callee.Mir.vid fn_refs
                       = Some [ "thread"; "scope" ] ->
                    IntMap.find_opt arg.Mir.vid closure_names
                | _ -> None)
              block.Mir.binstrs)
          fn.Mir.fblocks)
      m.Mir.mfns
  in
  let global_summaries =
    fixpoint_summaries (fun current fn ->
        Escape_summary.global_escape_of m.Mir.mdecls current fn)
  in
  let unknown_summaries =
    fixpoint_summaries (fun current fn ->
        Escape_summary.unknown_summary_of m.Mir.mdecls current fn)
  in
  let diags =
    List.sort_uniq
      (fun a b ->
        compare
          (a.Diagnostic.code, a.Diagnostic.message, a.Diagnostic.span)
          (b.Diagnostic.code, b.Diagnostic.message, b.Diagnostic.span))
      (List.concat_map
         (check_fn m.Mir.mdecls m.Mir.msynchronized summaries out_summaries
            global_summaries unknown_summaries scope_bodies)
         m.Mir.mfns)
  in
  match diags with [] -> Ok () | diags -> Error diags
