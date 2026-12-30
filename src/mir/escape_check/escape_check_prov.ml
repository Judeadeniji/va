open Va_hir
module IntMap = Map.Make (Int)

(* Provenance dataflow state and result provenance for escape
   checking, split from the sink checks in [Escape_check]. *)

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

let result_prov decls synchronized fn_refs summaries st instr result =
  if Mir.is_move_crossable_ty_in decls synchronized result.Mir.vty then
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
                  (IntMap.find_opt callee.Mir.vid fn_refs)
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
              else Escape_summary.lookup_summary summaries path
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
