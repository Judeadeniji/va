open Va_base
open Va_hir

type state = {
  slots : (int * Mir.provenance) list;
  values : (int * Mir.provenance) list;
  addr_slots : (int * int) list;
  slot_addr : (int * int) list;
  fn_ids : (int * string list) list;
  slot_fn : (int * string list) list;
}

let empty_state =
  {
    slots = [];
    values = [];
    addr_slots = [];
    slot_addr = [];
    fn_ids = [];
    slot_fn = [];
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
  {
    slots = join_map a.slots b.slots;
    values = join_map a.values b.values;
    addr_slots =
      List.filter (fun pair -> List.mem pair b.addr_slots) a.addr_slots;
    slot_addr = List.filter (fun pair -> List.mem pair b.slot_addr) a.slot_addr;
    fn_ids = List.filter (fun pair -> List.mem pair b.fn_ids) a.fn_ids;
    slot_fn = List.filter (fun pair -> List.mem pair b.slot_fn) a.slot_fn;
  }

let state_equal a b =
  List.sort compare a.slots = List.sort compare b.slots
  && List.sort compare a.values = List.sort compare b.values
  && List.sort compare a.addr_slots = List.sort compare b.addr_slots
  && List.sort compare a.slot_addr = List.sort compare b.slot_addr
  && List.sort compare a.fn_ids = List.sort compare b.fn_ids
  && List.sort compare a.slot_fn = List.sort compare b.slot_fn

let diag code span message = Diagnostic.error ~code ~span message

type ctx = {
  fn_refs : (int * string list) list;
  decls : Mir.type_decl list;
  collect : bool;
  mutable diags : Diagnostic.t list;
  (* Interprocedural summary: fn name -> parameter indices whose
     provenance may flow into the return value. *)
  summaries : (string * int list) list;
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

let rec may_ref = function
  | Hir.Ty_slice _ | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
  | Hir.Ty_sentinel_pointer _ | Hir.Ty_named _ | Hir.Ty_join_handle _ ->
      true
  | Hir.Ty_optional t | Hir.Ty_array (_, t) -> may_ref t
  | Hir.Ty_tuple ts -> List.exists may_ref ts
  | Hir.Ty_range t -> may_ref t
  | Hir.Ty_record fields -> List.exists (fun (_, t, _) -> may_ref t) fields
  | Hir.Ty_error_union (t, _) -> may_ref t
  | Hir.Ty_union ts -> List.exists may_ref ts
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let result_prov ctx st instr result =
  match instr.Mir.idesc with
  | Mir.Load slot ->
      if may_ref result.Mir.vty then slot_prov st slot.Mir.sid
      else result.Mir.vprov
  | Mir.Extract (v, _) ->
      if may_ref result.Mir.vty then
        join_prov result.Mir.vprov (value_prov st v)
      else result.Mir.vprov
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
  | Mir.Closure (_, captures) ->
      List.fold_left
        (fun acc capture ->
          if may_ref capture.Mir.vty then join_prov acc (value_prov st capture)
          else acc)
        result.Mir.vprov captures
  | Mir.Make_slice (base, _, _)
  | Mir.Index_addr (base, _)
  | Mir.Field_addr (base, _) ->
      join_prov result.Mir.vprov (value_prov st base)
  | Mir.Load_ptr addr -> (
      if not (may_ref result.Mir.vty) then result.Mir.vprov
      else
        match List.assoc_opt addr.Mir.vid st.addr_slots with
        | Some sid -> join_prov (slot_prov st sid) (value_prov st addr)
        | None -> join_prov result.Mir.vprov (value_prov st addr))
  | Mir.Call (callee, args, _) -> (
      if not (may_ref result.Mir.vty) then result.Mir.vprov
      else
        let path =
          match List.assoc_opt callee.Mir.vid st.fn_ids with
          | Some p -> p
          | None ->
              Option.value
                (List.assoc_opt callee.Mir.vid ctx.fn_refs)
                ~default:[ callee.Mir.vname ]
        in
        let last = match List.rev path with x :: _ -> x | [] -> "" in
        match
          match List.assoc_opt last ctx.summaries with
          | Some _ as s -> s
          | None -> List.assoc_opt (String.concat "." path) ctx.summaries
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
            match List.assoc_opt v.Mir.vid st.addr_slots with
            | Some sid ->
                {
                  st with
                  slot_addr =
                    (slot.Mir.sid, sid)
                    :: List.remove_assoc slot.Mir.sid st.slot_addr;
                }
            | None ->
                {
                  st with
                  slot_addr = List.remove_assoc slot.Mir.sid st.slot_addr;
                }
          in
          match
            match List.assoc_opt v.Mir.vid st.fn_ids with
            | Some _ as p -> p
            | None -> List.assoc_opt v.Mir.vid ctx.fn_refs
          with
          | Some path ->
              {
                st with
                slot_fn =
                  (slot.Mir.sid, path)
                  :: List.remove_assoc slot.Mir.sid st.slot_fn;
              }
          | None ->
              { st with slot_fn = List.remove_assoc slot.Mir.sid st.slot_fn }
        in
        let prov = value_prov st v in
        (match prov_depth prov with
        | Some depth when depth > slot.Mir.sdepth ->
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
        match List.assoc_opt addr.Mir.vid st.addr_slots with
        | Some sid -> set_slot st sid (join_prov (slot_prov st sid) prov)
        | None -> st)
    | Mir.Call (callee, args, _) ->
        let path =
          match List.assoc_opt callee.Mir.vid st.fn_ids with
          | Some p -> p
          | None ->
              Option.value
                (List.assoc_opt callee.Mir.vid ctx.fn_refs)
                ~default:[ callee.Mir.vname ]
        in
        if path = [ "thread"; "spawn" ] then
          List.iter
            (fun arg ->
              escape_diag ctx span (value_prov st arg)
                "unscoped thread.spawn capture";
              (* D-CON-6: mutable pointer/slice types cannot cross to
                 an unscoped spawn regardless of provenance. *)
              if Mir.has_mut_ref_ty_in ctx.decls arg.Mir.vty then
                report ctx
                  (diag "E0512" span
                     "mutable pointer/slice argument cannot be passed to \
                      unscoped thread.spawn (D-CON-6)"))
            args;
        st
    | Mir.Closure _ -> st
    | _ -> st
  in
  match instr.Mir.iresult with
  | Some result -> (
      let st = set_value st result (result_prov ctx st instr result) in
      let track sid =
        {
          st with
          addr_slots =
            (result.Mir.vid, sid)
            :: List.remove_assoc result.Mir.vid st.addr_slots;
        }
      in
      let st =
        match instr.Mir.idesc with
        | Mir.Addr_of slot -> track slot.Mir.sid
        | Mir.Field_addr (base, _) | Mir.Index_addr (base, _) -> (
            match List.assoc_opt base.Mir.vid st.addr_slots with
            | Some sid -> track sid
            | None -> st)
        | Mir.Load slot -> (
            match List.assoc_opt slot.Mir.sid st.slot_addr with
            | Some sid -> track sid
            | None -> st)
        | Mir.Load_ptr addr -> (
            match List.assoc_opt addr.Mir.vid st.addr_slots with
            | Some sid -> (
                match List.assoc_opt sid st.slot_addr with
                | Some pointee -> track pointee
                | None -> st)
            | None -> st)
        | Mir.Extract (base, _) -> (
            match List.assoc_opt base.Mir.vid st.addr_slots with
            | Some sid -> track sid
            | None -> st)
        | _ -> st
      in
      match instr.Mir.idesc with
      | Mir.Fn_ref path ->
          {
            st with
            fn_ids =
              (result.Mir.vid, path)
              :: List.remove_assoc result.Mir.vid st.fn_ids;
          }
      | Mir.Load slot -> (
          match List.assoc_opt slot.Mir.sid st.slot_fn with
          | Some path ->
              {
                st with
                fn_ids =
                  (result.Mir.vid, path)
                  :: List.remove_assoc result.Mir.vid st.fn_ids;
              }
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

let check_fn decls summaries (fn : Mir.fn) =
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
    let ctx = { fn_refs; decls; collect; diags = []; summaries } in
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
                    let acc = set_value acc param (value_prov acc arg) in
                    let acc =
                      match List.assoc_opt arg.Mir.vid acc.addr_slots with
                      | Some sid ->
                          {
                            acc with
                            addr_slots =
                              (param.Mir.vid, sid)
                              :: List.remove_assoc param.Mir.vid acc.addr_slots;
                          }
                      | None -> acc
                    in
                    match List.assoc_opt arg.Mir.vid acc.fn_ids with
                    | Some path ->
                        {
                          acc with
                          fn_ids =
                            (param.Mir.vid, path)
                            :: List.remove_assoc param.Mir.vid acc.fn_ids;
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
  | entry :: _ -> set_in entry.Mir.bid empty_state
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
let summary_of summaries (fn : Mir.fn) =
  let value_sources =
    ref (List.mapi (fun i (p : Mir.value) -> (p.Mir.vid, [ i ])) fn.Mir.fparams)
  in
  let slot_sources = ref [] in
  let fn_refs =
    List.concat_map
      (fun (block : Mir.block) ->
        List.filter_map
          (fun (instr : Mir.instr) ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | Mir.Fn_ref path, Some result -> Some (result.Mir.vid, path)
            | _ -> None)
          block.Mir.binstrs)
      fn.Mir.fblocks
  in
  let sources_of (v : Mir.value) =
    Option.value (List.assoc_opt v.Mir.vid !value_sources) ~default:[]
  in
  let union lists = List.sort_uniq compare (List.concat lists) in
  let instrs =
    List.concat_map (fun (b : Mir.block) -> b.Mir.binstrs) fn.Mir.fblocks
  in
  for _ = 1 to 6 do
    List.iter
      (fun (instr : Mir.instr) ->
        let set_result sources =
          match instr.Mir.iresult with
          | Some result ->
              let old = sources_of result in
              value_sources :=
                (result.Mir.vid, union [ old; sources ])
                :: List.remove_assoc result.Mir.vid !value_sources
          | None -> ()
        in
        match instr.Mir.idesc with
        | Mir.Store (slot, v) ->
            let old =
              Option.value
                (List.assoc_opt slot.Mir.sid !slot_sources)
                ~default:[]
            in
            slot_sources :=
              (slot.Mir.sid, union [ old; sources_of v ])
              :: List.remove_assoc slot.Mir.sid !slot_sources
        | Mir.Load slot ->
            set_result
              (Option.value
                 (List.assoc_opt slot.Mir.sid !slot_sources)
                 ~default:[])
        | Mir.Call (callee, args, _) -> (
            let path =
              Option.value
                (List.assoc_opt callee.Mir.vid fn_refs)
                ~default:[ callee.Mir.vname ]
            in
            let last = match List.rev path with x :: _ -> x | [] -> "" in
            match
              match List.assoc_opt last summaries with
              | Some _ as s -> s
              | None -> List.assoc_opt (String.concat "." path) summaries
            with
            | Some sources ->
                set_result
                  (union
                     (List.filter_map
                        (fun (i, arg) ->
                          if List.mem i sources then Some (sources_of arg)
                          else None)
                        (List.mapi (fun i arg -> (i, arg)) args)))
            | None -> set_result (union (List.map sources_of args)))
        | Mir.Aggregate (_, vs) -> set_result (union (List.map sources_of vs))
        | Mir.Closure (_, captures) ->
            set_result (union (List.map sources_of captures))
        | Mir.Extract (v, _)
        | Mir.Convert (v, _)
        | Mir.Make_optional (Some v)
        | Mir.Make_error_union (v, _)
        | Mir.Unwrap_error v
        | Mir.Unwrap_optional v
        | Mir.Load_ptr v
        | Mir.Make_slice (v, _, _)
        | Mir.Field_addr (v, _)
        | Mir.Index_addr (v, _) ->
            set_result (sources_of v)
        | _ -> ())
      instrs;
    (* Block parameters inherit jump argument sources. *)
    List.iter
      (fun (block : Mir.block) ->
        let edges =
          match block.Mir.bterm.Mir.tdesc with
          | Mir.Jump (bid, args) -> [ (bid, args) ]
          | Mir.Branch (_, t, targs, e, eargs) -> [ (t, targs); (e, eargs) ]
          | _ -> []
        in
        List.iter
          (fun (bid, args) ->
            match
              List.find_opt
                (fun (b : Mir.block) -> b.Mir.bid = bid)
                fn.Mir.fblocks
            with
            | Some succ when List.length args = List.length succ.Mir.bparams ->
                List.iter2
                  (fun arg param ->
                    let old = sources_of param in
                    value_sources :=
                      (param.Mir.vid, union [ old; sources_of arg ])
                      :: List.remove_assoc param.Mir.vid !value_sources)
                  args succ.Mir.bparams
            | _ -> ())
          edges)
      fn.Mir.fblocks
  done;
  union
    (List.filter_map
       (fun (block : Mir.block) ->
         match block.Mir.bterm.Mir.tdesc with
         | Mir.Return (Some v) -> Some (sources_of v)
         | _ -> None)
       fn.Mir.fblocks)

let check _target (m : Mir.module_) =
  let summaries =
    let rec fixpoint rounds current =
      if rounds <= 0 then current
      else
        let next =
          List.map
            (fun (fn : Mir.fn) -> (fn.Mir.fname, summary_of current fn))
            m.Mir.mfns
        in
        if next = current then current else fixpoint (rounds - 1) next
    in
    fixpoint 8 (List.map (fun (fn : Mir.fn) -> (fn.Mir.fname, [])) m.Mir.mfns)
  in
  let diags =
    List.sort_uniq
      (fun a b ->
        compare
          (a.Diagnostic.code, a.Diagnostic.message, a.Diagnostic.span)
          (b.Diagnostic.code, b.Diagnostic.message, b.Diagnostic.span))
      (List.concat_map (check_fn m.Mir.mdecls summaries) m.Mir.mfns)
  in
  match diags with [] -> Ok () | diags -> Error diags
