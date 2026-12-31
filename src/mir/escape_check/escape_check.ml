open Va_base
open Va_hir
module IntMap = Escape_check_prov.IntMap
open Escape_check_prov

(* Dataflow state keyed by slot/value id. Maps, not association
   lists: set/join/equality on lists made escape checking quadratic
   in function size, which dominated MIR time on stdlib modules. *)
let diag code span message = Diagnostic.error ~code ~span message

type ctx = {
  fn : Mir.fn;
  fn_refs : string list IntMap.t;
  closure_captures : Mir.value list IntMap.t;
  synchronized : string list list;
  decls : Mir.type_decl list;
  module_name : string;
  fn_name : string;
  exempt_closures : int list;
  spawn_args : int list;
  reported_values : int list ref;
  reported_slots : int list ref;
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
        (Escape_check_backdrop.diag span ("allowed to escape via " ^ sink))
  | Mir.Prov_unknown | Mir.Prov_static -> ()

(* Type-based Backdrop sink rules: a value whose expanded type
   contains a view is frame-bound wherever it was produced, so
   parameters and generic instantiations are covered without
   provenance. The defining backdrop module constructs views and is
   exempt. [reported_*] suppress a second diagnostic for the same
   value reaching a second sink through a local slot (aggregate
   construction then return of the same local). *)
let contains_view ctx ty =
  ctx.module_name <> "backdrop" && Escape_check_backdrop.contains ctx.decls ty

let report_sink ctx span sink vid =
  if ctx.collect then (
    ctx.diags <- Escape_check_backdrop.diag span sink :: ctx.diags;
    match vid with
    | Some vid ->
        if not (List.mem vid !(ctx.reported_values)) then
          ctx.reported_values := vid :: !(ctx.reported_values)
    | None -> ())

let transfer_instr ctx st (instr : Mir.instr) =
  let span = instr.Mir.ispan in
  (match (instr.Mir.idesc, instr.Mir.iresult) with
  | Mir.Aggregate _, Some result
    when contains_view ctx result.Mir.vty
         && not (st.scope_depth > 0 && List.mem result.Mir.vid ctx.spawn_args)
    ->
      report_sink ctx span "stored in a struct field, tuple, array, or union"
        (Some result.Mir.vid)
  | Mir.Make_optional (Some _), Some result
    when contains_view ctx result.Mir.vty ->
      report_sink ctx span "wrapped in an optional" (Some result.Mir.vid)
  | Mir.Make_error_union _, Some result when contains_view ctx result.Mir.vty ->
      report_sink ctx span "wrapped in an error union" (Some result.Mir.vid)
  | Mir.Closure (_, captures), Some result
    when st.scope_depth = 0
         && (not (List.mem result.Mir.vid ctx.exempt_closures))
         && List.exists
              (fun (c : Mir.value) -> contains_view ctx c.Mir.vty)
              captures ->
      report_sink ctx span "captured by a closure outside `thread.scope`"
        (Some result.Mir.vid)
  | Mir.Convert (v, ty), Some result
    when contains_view ctx result.Mir.vty
         && v.Mir.vty <> ty
         &&
         match ty with
         | Hir.Ty_union _ | Hir.Ty_optional _ | Hir.Ty_error_union _ -> true
         | _ -> false ->
      report_sink ctx span "wrapped in a union or optional"
        (Some result.Mir.vid)
  | Mir.Call (callee, _, _), Some result
    when contains_view ctx result.Mir.vty
         &&
         match IntMap.find_opt callee.Mir.vid ctx.fn_refs with
         | Some path -> Escape_check_backdrop.is_variant_ctor ctx.decls path
         | None -> false ->
      report_sink ctx span "stored in a struct field, tuple, array, or union"
        (Some result.Mir.vid)
  | Mir.Store_ptr (_, v), _ when contains_view ctx v.Mir.vty ->
      report_sink ctx span
        "stored through a pointer, into heap storage, or into a module global"
        (Some v.Mir.vid)
  | _ -> ());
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
        if ctx.collect then
          if List.mem v.Mir.vid !(ctx.reported_values) then (
            if not (List.mem slot.Mir.sid !(ctx.reported_slots)) then
              ctx.reported_slots := slot.Mir.sid :: !(ctx.reported_slots))
          else
            ctx.reported_slots :=
              List.filter (fun sid -> sid <> slot.Mir.sid) !(ctx.reported_slots);
        let prov = value_prov st v in
        (match prov_depth prov with
        | Some depth
          when depth > slot.Mir.sdepth
               && (not (contains_view ctx v.Mir.vty))
               && not
                    (match prov with
                    | Mir.Prov_frame (name, _) ->
                        name = "callback place:" ^ slot.Mir.sname
                    | _ -> false) ->
            escape_diag ctx span prov
              ("assignment to outer-frame variable `" ^ slot.Mir.sname ^ "`")
        | Some _ | None -> ());
        let st = set_slot st slot.Mir.sid prov in
        let st =
          {
            st with
            external_slots =
              IntMap.add slot.Mir.sid (is_external st v) st.external_slots;
          }
        in
        record_alias st slot.Mir.sid (origins_of st v)
    | Mir.Store_ptr (addr, v) ->
        let prov = value_prov st v in
        let addr_prov = value_prov st addr in
        (match (prov_depth prov, addr_prov) with
        | Some depth, Mir.Prov_frame (_, addr_depth) when addr_depth >= depth ->
            ()
        | Some _, _ when contains_view ctx v.Mir.vty -> ()
        | Some _, _ -> escape_diag ctx span prov "store through pointer"
        | None, _ -> ());
        let st =
          match IntMap.find_opt addr.Mir.vid st.addr_slots with
          | Some sid -> taint_origins st [ (sid, 0) ] prov
          | None -> st
        in
        taint_origins st (origins_of st addr) prov
    | Mir.Call (callee, args, kind) ->
        let path =
          match IntMap.find_opt callee.Mir.vid st.fn_ids with
          | Some p -> Some p
          | None -> IntMap.find_opt callee.Mir.vid ctx.fn_refs
        in
        let lookup table =
          match path with
          | Some path -> Escape_summary.lookup_summary table path
          | None -> None
        in
        if kind = Mir.Call_extern then
          List.iter
            (fun arg ->
              if contains_view ctx arg.Mir.vty then
                report_sink ctx span "passed to an extern function"
                  (Some arg.Mir.vid))
            args;
        if path = Some [ "thread"; "spawn" ] then (
          (* Spawn failure cleanup is generated per spawn site from
             the capture layout. A function value whose captures are
             not visible here could carry a must-consume handle that
             nobody would finish if starting the child fails, so it
             cannot be spawned, including inside [unsafe]: [unsafe]
             asserts synchronization and cannot assert an obligation
             away. Safe code already rejects this shape in the race
             checker; this is the backstop for [unsafe]. *)
          (match args with
          | f :: _ when Mir.closure_capture_tys ctx.fn f = None ->
              report ctx
                (diag "E0518" span
                   "this function value cannot be spawned, because its \
                    captures are not visible here, so if starting the child \
                    fails the compiler cannot finish any must-consume handle \
                    it captured. Spawn a named function or a closure literal, \
                    whose captures the compiler can see")
          | _ :: _ | [] -> ());
          List.iter
            (fun arg ->
              if st.scope_depth = 0 && contains_view ctx arg.Mir.vty then
                report_sink ctx span "passed to an unscoped `thread.spawn`"
                  (Some arg.Mir.vid);
              (* Inside thread.scope the child is joined before the
                 scope ends, so a stack-linked backdrop may be passed. *)
              (match value_prov st arg with
              | _ when contains_view ctx arg.Mir.vty -> ()
              | Mir.Prov_backdrop_stack _ when st.scope_depth > 0 -> ()
              | Mir.Prov_frame ("closure", _) when st.scope_depth > 0 -> ()
              | Mir.Prov_frame ("closure", _)
                when match Mir.closure_capture_tys ctx.fn arg with
                     | Some capture_tys ->
                         List.for_all
                           (Mir.is_move_crossable_ty_in ctx.decls
                              ctx.synchronized)
                           capture_tys
                     | None -> false ->
                  (* Move capture: every capture copies into the spawn
                     state block, so nothing points into this frame.
                     Capture already consumed must-consume handles. *)
                  ()
              | prov ->
                  escape_diag ctx span prov "unscoped thread.spawn capture");
              (* Mutable pointer/slice types cannot cross to an
                 unscoped spawn regardless of provenance. Inside a
                 scope the child is joined before the frame ends, so
                 a backdrop view argument is admitted there. *)
              if
                st.scope_depth = 0
                && Mir.has_mut_ref_ty_in ctx.decls ctx.synchronized arg.Mir.vty
              then
                report ctx
                  (diag "E0512" span
                     "mutable pointer/slice argument cannot be passed to \
                      unscoped thread.spawn"))
            args);
        let st =
          apply_out_pairs
            ~report:(fun prov sink -> escape_diag ctx span prov sink)
            ctx.out_summaries path args st
        in
        let st = taint_closure_call ctx.decls path callee args st in
        (match lookup ctx.global_summaries with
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
           | Some _ -> lookup ctx.unknown_summaries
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
        if path = Some [ "thread"; "scope_enter" ] then
          { st with scope_depth = st.scope_depth + 1 }
        else if path = Some [ "thread"; "scope_exit" ] then
          { st with scope_depth = max 0 (st.scope_depth - 1) }
        else st
    | Mir.Closure _ -> st
    | _ -> st
  in
  match instr.Mir.iresult with
  | Some result -> (
      (if ctx.collect then
         match instr.Mir.idesc with
         | Mir.Load slot
           when List.mem slot.Mir.sid !(ctx.reported_slots)
                && not (List.mem result.Mir.vid !(ctx.reported_values)) ->
             ctx.reported_values := result.Mir.vid :: !(ctx.reported_values)
         | _ -> ());
      let origins, is_ext =
        result_origin_external ctx.fn_refs ctx.summaries st instr
      in
      let st =
        set_value st result
          (result_prov ctx.decls ctx.synchronized ctx.fn_refs ctx.summaries st
             instr result)
      in
      let st =
        {
          st with
          origin_slots = IntMap.add result.Mir.vid origins st.origin_slots;
          external_values = IntMap.add result.Mir.vid is_ext st.external_values;
        }
      in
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
      if contains_view ctx v.Mir.vty then (
        if
          (not (String.starts_with ~prefix:"init." ctx.fn_name))
          && not (List.mem v.Mir.vid !(ctx.reported_values))
        then
          report_sink ctx term.Mir.tspan "returned from a function"
            (Some v.Mir.vid))
      else if
        (* A defer body runs after the return value is materialized
           but before the caller resumes, and may have tainted a
           container the return value aliases. *)
        Mir.has_ref_ty_in ctx.decls v.Mir.vty
      then
        let prov =
          List.fold_left
            (fun acc (sid, _) -> join_prov acc (slot_prov st sid))
            (value_prov st v) (origins_of st v)
        in
        escape_diag ctx term.Mir.tspan prov "return value"
  | Mir.Return None
  | Mir.Jump _ | Mir.Branch _ | Mir.Switch _ | Mir.Trap _ | Mir.Resume_panic ->
      ());
  st

let check_fn module_name decls synchronized summaries out_summaries
    global_summaries unknown_summaries scope_bodies (fn : Mir.fn) =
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
  let exempt_closures, spawn_args =
    Escape_check_summaries.exempt_and_spawn_args fn
  in
  let reported_values = ref [] in
  let reported_slots = ref [] in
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
        fn;
        fn_refs;
        closure_captures;
        synchronized;
        decls;
        module_name;
        fn_name = fn.Mir.fname;
        exempt_closures;
        spawn_args;
        reported_values;
        reported_slots;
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
      | Mir.Branch (_, t, targs, e, eargs, _) -> [ (t, targs); (e, eargs) ]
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
                    let acc =
                      {
                        acc with
                        origin_slots =
                          IntMap.add param.Mir.vid (origins_of acc arg)
                            acc.origin_slots;
                        external_values =
                          IntMap.add param.Mir.vid (is_external acc arg)
                            acc.external_values;
                      }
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
          external_values =
            List.fold_left
              (fun acc (param : Mir.value) -> IntMap.add param.Mir.vid true acc)
              IntMap.empty fn.Mir.fparams;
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

let check _target (m : Mir.module_) =
  let s = Escape_check_summaries.compute m in
  let global_diags =
    if m.Mir.mname = "backdrop" then []
    else
      List.filter_map
        (fun (g : Mir.global) ->
          if Escape_check_backdrop.contains m.Mir.mdecls g.Mir.gty then
            Some
              (Escape_check_backdrop.diag g.Mir.gspan
                 "stored in a module global")
          else None)
        m.Mir.mglobals
      @ List.filter_map
          (fun (fn : Mir.fn) ->
            if
              fn.Mir.fextern <> None
              && Escape_check_backdrop.contains m.Mir.mdecls fn.Mir.fret
            then
              Some
                (Escape_check_backdrop.diag fn.Mir.fspan
                   "returned from an extern function")
            else None)
          m.Mir.mfns
  in
  let diags =
    List.sort_uniq
      (fun a b ->
        compare
          (a.Diagnostic.code, a.Diagnostic.message, a.Diagnostic.span)
          (b.Diagnostic.code, b.Diagnostic.message, b.Diagnostic.span))
      (global_diags
      @ List.concat_map
          (check_fn m.Mir.mname m.Mir.mdecls m.Mir.msynchronized s.summaries
             s.out_summaries s.global_summaries s.unknown_summaries
             s.scope_bodies)
          m.Mir.mfns)
  in
  match diags with [] -> Ok () | diags -> Error diags
