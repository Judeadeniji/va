open Va_base
open Va_hir

type state = {
  slots : (int * Mir.provenance) list;
  values : (int * Mir.provenance) list;
}

let empty_state = { slots = []; values = [] }

let join_prov a b =
  match (a, b) with
  | (Mir.Prov_frame _ as p), _ -> p
  | _, (Mir.Prov_frame _ as p) -> p
  | (Mir.Prov_backdrop_stack _ as p), _ -> p
  | _, (Mir.Prov_backdrop_stack _ as p) -> p
  | Mir.Prov_static, _ -> Mir.Prov_static
  | _, Mir.Prov_static -> Mir.Prov_static
  | Mir.Prov_unknown, Mir.Prov_unknown -> Mir.Prov_unknown

let slot_prov st sid =
  Option.value (List.assoc_opt sid st.slots) ~default:Mir.Prov_unknown

let value_prov st v =
  match List.assoc_opt v.Mir.vid st.values with
  | Some p -> p
  | None -> v.Mir.vprov

let set_slot st sid p =
  { st with slots = (sid, p) :: List.remove_assoc sid st.slots }

let set_value st v p =
  { st with values = (v.Mir.vid, p) :: List.remove_assoc v.Mir.vid st.values }

let join_state a b =
  let join_map ma mb =
    let ids = List.sort_uniq compare (List.map fst ma @ List.map fst mb) in
    List.map
      (fun id ->
        let pa =
          Option.value (List.assoc_opt id ma) ~default:Mir.Prov_unknown
        in
        let pb =
          Option.value (List.assoc_opt id mb) ~default:Mir.Prov_unknown
        in
        (id, join_prov pa pb))
      ids
  in
  { slots = join_map a.slots b.slots; values = join_map a.values b.values }

let state_equal a b =
  List.sort compare a.slots = List.sort compare b.slots
  && List.sort compare a.values = List.sort compare b.values

let diag code span message =
  { Diagnostic.severity = Diagnostic.Error; code; message; span }

type ctx = {
  fn_refs : (int * string list) list;
  collect : bool;
  mutable diags : Diagnostic.t list;
}

let report ctx d = if ctx.collect then ctx.diags <- d :: ctx.diags

let escape_diag ctx span prov sink =
  match prov with
  | Mir.Prov_frame (name, _) ->
      report ctx
        (diag "E0510" span
           (Printf.sprintf
              "frame reference to `%s` escapes via %s (D-MEM-14 lexical frame \
               regions)"
              name sink))
  | Mir.Prov_backdrop_stack _ ->
      report ctx
        (diag "E0511" span
           (Printf.sprintf
              "stack-linked backdrop.Backdrop escapes via %s; only \
               thread.scope children may receive it, unscoped thread.spawn \
               requires with_cancel(alloc) (D-CON-15)"
              sink))
  | Mir.Prov_unknown | Mir.Prov_static -> ()

let prov_depth = function
  | Mir.Prov_frame (_, depth) -> Some depth
  | Mir.Prov_backdrop_stack depth -> Some depth
  | Mir.Prov_unknown | Mir.Prov_static -> None

let result_prov st instr result =
  match instr.Mir.idesc with
  | Mir.Load slot -> slot_prov st slot.Mir.sid
  | Mir.Extract (v, _) -> join_prov result.Mir.vprov (value_prov st v)
  | Mir.Aggregate (_, vs) ->
      List.fold_left
        (fun acc v -> join_prov acc (value_prov st v))
        result.Mir.vprov vs
  | Mir.Make_optional (Some v)
  | Mir.Make_error_union (v, _)
  | Mir.Unwrap_error v
  | Mir.Unwrap_optional v
  | Mir.Convert (v, _) ->
      join_prov result.Mir.vprov (value_prov st v)
  | Mir.Call (callee, args, _) -> (
      (* collections .view()/.as_str() style views keep receiver
         provenance when the result is a slice/str (roadmap Phase 3). *)
      match result.Mir.vty with
      | Hir.Ty_slice _ | Hir.Ty_str -> (
          match args with
          | receiver :: _ -> join_prov result.Mir.vprov (value_prov st receiver)
          | [] -> result.Mir.vprov)
      | _ ->
          ignore callee;
          result.Mir.vprov)
  | _ -> result.Mir.vprov

let transfer_instr ctx st (instr : Mir.instr) =
  let span = instr.Mir.ispan in
  let st =
    match instr.Mir.idesc with
    | Mir.Store (slot, v) ->
        let prov = value_prov st v in
        (match prov_depth prov with
        | Some depth when depth > slot.Mir.sdepth ->
            escape_diag ctx span prov
              ("assignment to outer-frame variable `" ^ slot.Mir.sname ^ "`")
        | Some _ | None -> ());
        set_slot st slot.Mir.sid prov
    | Mir.Store_ptr (addr, v) ->
        let prov = value_prov st v in
        let addr_prov = value_prov st addr in
        (match (prov_depth prov, addr_prov) with
        | Some depth, Mir.Prov_frame (_, addr_depth) when addr_depth >= depth ->
            ()
        | Some _, _ -> escape_diag ctx span prov "store through pointer"
        | None, _ -> ());
        st
    | Mir.Call (callee, args, _) ->
        let path =
          Option.value
            (List.assoc_opt callee.Mir.vid ctx.fn_refs)
            ~default:[ callee.Mir.vname ]
        in
        if path = [ "thread"; "spawn" ] then
          List.iter
            (fun arg ->
              escape_diag ctx span (value_prov st arg)
                "unscoped thread.spawn capture")
            args;
        st
    | Mir.Closure (_, captures) ->
        List.iter
          (fun capture ->
            match value_prov st capture with
            | Mir.Prov_frame _ as prov ->
                escape_diag ctx span prov "closure capture"
            | Mir.Prov_backdrop_stack _ | Mir.Prov_unknown | Mir.Prov_static ->
                ())
          captures;
        st
    | _ -> st
  in
  match instr.Mir.iresult with
  | Some result -> set_value st result (result_prov st instr result)
  | None -> st

let transfer_terminator ctx st term =
  (match term.Mir.tdesc with
  | Mir.Return (Some v) ->
      escape_diag ctx term.Mir.tspan (value_prov st v) "return value"
  | Mir.Return None
  | Mir.Jump _ | Mir.Branch _ | Mir.Switch _ | Mir.Trap _ | Mir.Resume_panic ->
      ());
  st

let check_fn (fn : Mir.fn) =
  let fn_refs =
    List.concat_map
      (fun block ->
        List.filter_map
          (fun instr ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | Mir.Fn_ref path, Some result -> Some (result.Mir.vid, path)
            | _ -> None)
          block.Mir.binstrs)
      fn.Mir.fblocks
  in
  let blocks_by_id = List.map (fun b -> (b.Mir.bid, b)) fn.Mir.fblocks in
  let in_states = ref [] in
  let get_in bid = List.assoc_opt bid !in_states in
  let set_in bid s =
    in_states := (bid, s) :: List.remove_assoc bid !in_states
  in
  let run_block collect block =
    let ctx = { fn_refs; collect; diags = [] } in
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
    List.fold_left
      (fun changed (bid, args) ->
        match List.assoc_opt bid blocks_by_id with
        | None -> changed
        | Some succ -> (
            let base_state =
              match List.assoc_opt bid unwind_states with
              | Some s when args = [] -> s
              | _ -> out_state
            in
            let edge =
              if List.length args = List.length succ.Mir.bparams then
                List.fold_left2
                  (fun acc arg param ->
                    set_value acc param (value_prov acc arg))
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
      let _, d, _ = run_block true block in
      d)
    fn.Mir.fblocks

let check _target (m : Mir.module_) =
  match List.concat_map check_fn m.Mir.mfns with
  | [] -> Ok ()
  | diags -> Error diags
