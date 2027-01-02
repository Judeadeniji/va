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
  (* Local slots a value was loaded or derived from, with slot
     depth: a store through the value taints those slots, so a
     container that received a frame value is itself frame-bound
     when it later reaches a sink. *)
  origin_slots : (int * int) list IntMap.t;
  (* Values and slots whose storage may outlive this frame
     because they derive from a parameter or a global. A store
     through an external destination is an escape; a store
     through a local destination only taints its origin slot. *)
  external_values : bool IntMap.t;
  external_slots : bool IntMap.t;
  (* Slots holding copies of the same container header share its
     buffer: tainting one taints the group. This covers defer
     capture copies and plain aliasing assignments. *)
  alias_slots : int list IntMap.t;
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
    origin_slots = IntMap.empty;
    external_values = IntMap.empty;
    external_slots = IntMap.empty;
    alias_slots = IntMap.empty;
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
  let join_origin_map ma mb =
    IntMap.merge
      (fun _ pa pb ->
        match (pa, pb) with
        | Some x, Some y -> Some (List.sort_uniq compare (x @ y))
        | Some x, None -> Some x
        | None, Some y -> Some y
        | None, None -> None)
      ma mb
  in
  let join_bool_map ma mb =
    IntMap.merge
      (fun _ pa pb ->
        match (pa, pb) with
        | Some x, Some y -> Some (x || y)
        | Some x, None -> Some x
        | None, Some y -> Some y
        | None, None -> None)
      ma mb
  in
  {
    slots = join_prov_map a.slots b.slots;
    values = join_prov_map a.values b.values;
    addr_slots = join_pair_map a.addr_slots b.addr_slots;
    slot_addr = join_pair_map a.slot_addr b.slot_addr;
    fn_ids = join_pair_map a.fn_ids b.fn_ids;
    slot_fn = join_pair_map a.slot_fn b.slot_fn;
    origin_slots = join_origin_map a.origin_slots b.origin_slots;
    external_values = join_bool_map a.external_values b.external_values;
    external_slots = join_bool_map a.external_slots b.external_slots;
    alias_slots =
      IntMap.merge
        (fun _ pa pb ->
          match (pa, pb) with
          | Some x, Some y -> Some (List.sort_uniq compare (x @ y))
          | Some x, None -> Some x
          | None, Some y -> Some y
          | None, None -> None)
        a.alias_slots b.alias_slots;
    scope_depth = min a.scope_depth b.scope_depth;
  }

let state_equal a b =
  IntMap.equal ( = ) a.slots b.slots
  && IntMap.equal ( = ) a.values b.values
  && IntMap.equal ( = ) a.addr_slots b.addr_slots
  && IntMap.equal ( = ) a.slot_addr b.slot_addr
  && IntMap.equal ( = ) a.fn_ids b.fn_ids
  && IntMap.equal ( = ) a.slot_fn b.slot_fn
  && IntMap.equal ( = ) a.origin_slots b.origin_slots
  && IntMap.equal ( = ) a.external_values b.external_values
  && IntMap.equal ( = ) a.external_slots b.external_slots
  && IntMap.equal ( = ) a.alias_slots b.alias_slots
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
            | Some p -> Some p
            | None -> IntMap.find_opt callee.Mir.vid fn_refs
          in
          if path = Some [ "thread"; "spawn" ] then
            (* The JoinHandle is fresh; the child's captures do not flow
             into it. Capture escape is checked at the spawn call. *)
            result.Mir.vprov
          else
            match
              match path with
              | Some path -> Escape_summary.lookup_summary summaries path
              | None -> None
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
    | Mir.Intrinsic (_, _, _, vs) ->
        (* Casts such as @bit_cast and @align_cast keep the
           operand's storage; dropping provenance here let a frame
           slice escape through a cast. *)
        if may_ref result.Mir.vty then
          List.fold_left
            (fun acc v -> join_prov acc (value_prov st v))
            result.Mir.vprov vs
        else result.Mir.vprov
    | Mir.Binary (_, a, b, _) ->
        if may_ref result.Mir.vty then
          join_prov
            (join_prov result.Mir.vprov (value_prov st a))
            (value_prov st b)
        else result.Mir.vprov
    | Mir.Unary (_, v) ->
        if may_ref result.Mir.vty then
          join_prov result.Mir.vprov (value_prov st v)
        else result.Mir.vprov
    | _ -> result.Mir.vprov

let origins_of st v =
  Option.value (IntMap.find_opt v.Mir.vid st.origin_slots) ~default:[]

let is_external st v =
  Option.value (IntMap.find_opt v.Mir.vid st.external_values) ~default:false

let call_path fn_refs st callee =
  match IntMap.find_opt callee.Mir.vid st.fn_ids with
  | Some p -> Some p
  | None -> IntMap.find_opt callee.Mir.vid fn_refs

(* Origin slots and externality of an instruction result, mirroring
   the provenance rules in [result_prov]. *)
let result_origin_external fn_refs summaries st instr =
  let union_origins vs =
    List.sort_uniq compare (List.concat_map (origins_of st) vs)
  in
  let any_external vs = List.exists (is_external st) vs in
  match instr.Mir.idesc with
  | Mir.Load slot ->
      ( [ (slot.Mir.sid, slot.Mir.sdepth) ],
        Option.value
          (IntMap.find_opt slot.Mir.sid st.external_slots)
          ~default:false )
  | Mir.Addr_of slot -> ([ (slot.Mir.sid, slot.Mir.sdepth) ], false)
  | Mir.Global_ref _ -> ([], true)
  | Mir.Call (callee, args, _) -> (
      let path = call_path fn_refs st callee in
      if path = Some [ "thread"; "spawn" ] then ([], false)
      else
        match
          match path with
          | Some path -> Escape_summary.lookup_summary summaries path
          | None -> None
        with
        | Some sources ->
            let flowing =
              List.filter_map
                (fun (i, arg) -> if List.mem i sources then Some arg else None)
                (List.mapi (fun i arg -> (i, arg)) args)
            in
            (union_origins flowing, any_external flowing)
        | None -> (union_origins args, any_external args))
  | Mir.Aggregate (_, vs) | Mir.Closure (_, vs) | Mir.Intrinsic (_, _, _, vs) ->
      (union_origins vs, any_external vs)
  | Mir.Binary (_, a, b, _) -> (union_origins [ a; b ], any_external [ a; b ])
  | Mir.Extract (v, _)
  | Mir.Convert (v, _)
  | Mir.Make_optional (Some v)
  | Mir.Make_error_union (v, _)
  | Mir.Unwrap_error v
  | Mir.Unwrap_optional v
  | Mir.Make_slice (v, _, _)
  | Mir.Field_addr (v, _)
  | Mir.Index_addr (v, _)
  | Mir.Load_ptr v
  | Mir.Unary (_, v) ->
      (origins_of st v, is_external st v)
  | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Store _
  | Mir.Store_ptr _ | Mir.Fn_ref _ | Mir.Fn_value _
  | Mir.Make_optional None
  | Mir.Is_error _ | Mir.Is_null _ | Mir.Slice_len _ | Mir.Bounds_check _
  | Mir.Utf8_boundary_check _ | Mir.Make_range _ | Mir.Asm _
  | Mir.Discriminant _ | Mir.Defer_mark _ ->
      ([], false)

let alias_group st sid =
  Option.value (IntMap.find_opt sid st.alias_slots) ~default:[ sid ]

let taint_slot st sid prov =
  List.fold_left
    (fun st member -> set_slot st member (join_prov (slot_prov st member) prov))
    st (alias_group st sid)

let taint_origins st origins prov =
  List.fold_left (fun st (sid, _) -> taint_slot st sid prov) st origins

(* Record that [slot] now holds a copy of a value originating in
   [origins]: the slots alias one buffer. *)
let record_alias st slot origins =
  let group =
    List.sort_uniq compare
      (slot :: List.concat_map (fun (sid, _) -> alias_group st sid) origins)
  in
  {
    st with
    alias_slots =
      List.fold_left
        (fun acc member -> IntMap.add member group acc)
        st.alias_slots group;
  }

(* Apply a callee's out-pairs at a call site. A store into a
   destination that originates in a local slot taints that slot:
   the container is frame-bound from here on, and a later return
   or outward store is rejected at that sink. A destination
   deriving from a parameter or a global may outlive the frame,
   so storing a frame value there escapes now. An address-of-slot
   destination is frame storage even when the slot holds a
   parameter value, because the store writes the slot. *)
let apply_out_pairs ~report out_summaries path args st =
  match
    match path with
    | Some path -> Escape_summary.lookup_summary out_summaries path
    | None -> None
  with
  | None -> st
  | Some pairs ->
      List.fold_left
        (fun st (src_i, out_i) ->
          match (List.nth_opt args src_i, List.nth_opt args out_i) with
          | Some src, Some out ->
              let prov = value_prov st src in
              let origins = origins_of st out in
              let address_of_slot = IntMap.mem out.Mir.vid st.addr_slots in
              (match prov_depth prov with
              | Some depth ->
                  if is_external st out && not address_of_slot then
                    report prov "store through an out-parameter"
                  else if origins = [] && not address_of_slot then
                    match value_prov st out with
                    | Mir.Prov_frame (_, addr_depth) when addr_depth >= depth ->
                        ()
                    | _ -> report prov "store through an out-parameter"
                  else
                    List.iter
                      (fun (_, slot_depth) ->
                        if depth > slot_depth then
                          report prov "store through an out-parameter")
                      origins
              | None -> ());
              taint_origins st origins prov
          | _ -> st)
        st pairs

(* A closure capturing frame places may mutate a captured
   container's buffer when called, directly or by a callee. Taint
   the slots it captured from; a later sink on those slots is then
   rejected. Spawn and scope are exempt: capture classification
   governs crossing there. *)
let taint_closure_call decls path callee args st =
  if path = Some [ "thread"; "spawn" ] || path = Some [ "thread"; "scope" ] then
    st
  else
    List.fold_left
      (fun st v ->
        let prov = value_prov st v in
        match prov_depth prov with
        | Some _ when Mir.has_fn_ty_in decls v.Mir.vty ->
            taint_origins st (origins_of st v) prov
        | Some _ | None -> st)
      st (callee :: args)
