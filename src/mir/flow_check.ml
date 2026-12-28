open Va_base
open Va_hir

type obligation = { ospan : Span.t; oname : string; oty : Hir.ty }

type oblig_state =
  | No_oblig
  | Live of obligation
  | Maybe_live of obligation
  | Consumed

type init_state = Init | Uninit | Maybe_init
type slot_state = { init : init_state; oblig : oblig_state }

type state = {
  slots : (int * slot_state) list;
  values : (int * oblig_state) list;
  origins : (int * int) list;
  global_addrs : int list;
}

let empty_state = { slots = []; values = []; origins = []; global_addrs = [] }

let slot_state st sid =
  match List.assoc_opt sid st.slots with
  | Some s -> s
  | None -> { init = Uninit; oblig = No_oblig }

let set_slot st sid s =
  { st with slots = (sid, s) :: List.remove_assoc sid st.slots }

let value_oblig st v =
  match List.assoc_opt v.Mir.vid st.values with Some o -> o | None -> No_oblig

let set_value st v o =
  { st with values = (v.Mir.vid, o) :: List.remove_assoc v.Mir.vid st.values }

let join_oblig a b =
  match (a, b) with
  | No_oblig, No_oblig -> No_oblig
  | Consumed, Consumed -> Consumed
  | Live o, Live _ -> Live o
  | Live o, _ | _, Live o -> Maybe_live o
  | Maybe_live o, _ | _, Maybe_live o -> Maybe_live o
  | No_oblig, Consumed | Consumed, No_oblig -> Consumed

let join_init a b =
  match (a, b) with
  | Init, Init -> Init
  | Uninit, Uninit -> Uninit
  | _ -> Maybe_init

let join_state a b =
  let slot_ids =
    List.sort_uniq compare (List.map fst a.slots @ List.map fst b.slots)
  in
  let value_ids =
    List.sort_uniq compare (List.map fst a.values @ List.map fst b.values)
  in
  {
    slots =
      List.map
        (fun sid ->
          let sa = slot_state a sid and sb = slot_state b sid in
          ( sid,
            {
              init = join_init sa.init sb.init;
              oblig = join_oblig sa.oblig sb.oblig;
            } ))
        slot_ids;
    values =
      List.map
        (fun vid ->
          let oa =
            Option.value (List.assoc_opt vid a.values) ~default:No_oblig
          in
          let ob =
            Option.value (List.assoc_opt vid b.values) ~default:No_oblig
          in
          (vid, join_oblig oa ob))
        value_ids;
    origins = List.filter (fun pair -> List.mem pair b.origins) a.origins;
    global_addrs =
      List.filter (fun vid -> List.mem vid b.global_addrs) a.global_addrs;
  }

let state_equal a b =
  let norm_slots s =
    List.sort compare
      (List.map (fun (sid, ss) -> (sid, ss.init, ss.oblig)) s.slots)
  in
  let norm_values s = List.sort compare s.values in
  norm_slots a = norm_slots b
  && norm_values a = norm_values b
  && List.sort compare a.origins = List.sort compare b.origins
  && List.sort compare a.global_addrs = List.sort compare b.global_addrs

let diag code span message =
  { Diagnostic.severity = Diagnostic.Error; code; message; span }

let ty_name ty = Hir_pp.ty_to_string ty

let is_bare_must_consume = function
  | Hir.Ty_join_handle _ -> true
  | Hir.Ty_named [ "backdrop"; "CancelSource" ] -> true
  | _ -> false

let callee_name (callee : Mir.value) instrs =
  (* Fn_ref result values are defined by an earlier instr in the fn;
     caller passes a vid -> path map built once per fn. *)
  ignore instrs;
  callee.Mir.vname

type ctx = {
  fn_refs : (int * string list) list;
  decls : Mir.type_decl list;
  collect : bool;
  mutable diags : Diagnostic.t list;
}

let must_consume ctx ty = Mir.is_must_consume_ty_in ctx.decls ty
let report ctx d = if ctx.collect then ctx.diags <- d :: ctx.diags

let check_value_use ctx st v span =
  match value_oblig st v with
  | Consumed ->
      report ctx
        (diag "E0502" span
           (Printf.sprintf
              "use of consumed %s value `%s` (D-CTL-9 must-consume)"
              (ty_name v.Mir.vty) v.Mir.vname))
  | Maybe_live o ->
      report ctx
        (diag "E0502" span
           (Printf.sprintf
              "use of %s value `%s` that may already be consumed on another \
               path (created at byte %d, D-CTL-9)"
              (ty_name o.oty) o.oname o.ospan.Span.start_off))
  | Live _ | No_oblig -> ()

let consume_value ctx st v span =
  check_value_use ctx st v span;
  match value_oblig st v with
  | Live _ | Maybe_live _ -> (
      let st = set_value st v Consumed in
      (* Consuming a loaded container moves the obligation out of its
         origin slot; extracting one payload does the same. *)
      match List.assoc_opt v.Mir.vid st.origins with
      | Some sid ->
          let ss = slot_state st sid in
          set_slot st sid { ss with oblig = Consumed }
      | None -> st)
  | No_oblig | Consumed -> st

let operands_of = function
  | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Load _
  | Mir.Addr_of _ | Mir.Global_ref _ | Mir.Fn_ref _ ->
      []
  | Mir.Store (_, v) -> [ v ]
  | Mir.Load_ptr v -> [ v ]
  | Mir.Store_ptr (a, v) -> [ a; v ]
  | Mir.Field_addr (v, _) -> [ v ]
  | Mir.Index_addr (a, b) -> [ a; b ]
  | Mir.Binary (_, a, b, _) -> [ a; b ]
  | Mir.Unary (_, v) -> [ v ]
  | Mir.Call (callee, args, _) -> callee :: args
  | Mir.Intrinsic (_, _, _, args) -> args
  | Mir.Convert (v, _) -> [ v ]
  | Mir.Aggregate (_, vs) -> vs
  | Mir.Extract (v, _) -> [ v ]
  | Mir.Make_optional None -> []
  | Mir.Make_optional (Some v) -> [ v ]
  | Mir.Make_error_union (v, _) -> [ v ]
  | Mir.Is_error v -> [ v ]
  | Mir.Unwrap_error v -> [ v ]
  | Mir.Unwrap_optional v -> [ v ]
  | Mir.Is_null v -> [ v ]
  | Mir.Make_slice (a, b, c) -> [ a; b; c ]
  | Mir.Slice_len v -> [ v ]
  | Mir.Bounds_check (a, b) -> [ a; b ]
  | Mir.Make_range (a, b, _) -> [ a; b ]
  | Mir.Closure (_, captures) -> captures
  | Mir.Asm (_, operands, _) -> List.map fst operands
  | Mir.Discriminant (v, _) -> [ v ]

let transfer_instr ctx st (instr : Mir.instr) =
  let span = instr.Mir.ispan in
  let st =
    match instr.Mir.idesc with
    | Mir.Load slot ->
        let ss = slot_state st slot.Mir.sid in
        if ss.init <> Init then
          report ctx
            (diag "E0500" span
               (Printf.sprintf
                  "use of possibly uninitialized `%s` (D-CTL-9 definite \
                   initialization)"
                  slot.Mir.sname));
        (match ss.oblig with
        | Consumed when is_bare_must_consume slot.Mir.sty ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "use of consumed %s `%s` (D-CTL-9 must-consume)"
                    (ty_name slot.Mir.sty) slot.Mir.sname))
        | Maybe_live o ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "use of %s `%s` that may already be consumed on another \
                     path (created at byte %d, D-CTL-9)"
                    (ty_name o.oty) o.oname o.ospan.Span.start_off))
        | Live _ | No_oblig | Consumed -> ());
        (* Load of a bare must-consume slot moves the obligation out.
           Container slots keep it until a payload is extracted. *)
        if is_bare_must_consume slot.Mir.sty then
          set_slot st slot.Mir.sid { ss with oblig = Consumed }
        else st
    | Mir.Store (slot, v) ->
        let ss = slot_state st slot.Mir.sid in
        (match ss.oblig with
        | Live o | Maybe_live o ->
            report ctx
              (diag "E0501" span
                 (Printf.sprintf
                    "%s `%s` overwritten without being consumed (created at \
                     byte %d, D-CTL-9 must-consume)"
                    (ty_name o.oty) o.oname o.ospan.Span.start_off))
        | No_oblig | Consumed -> ());
        let oblig =
          if must_consume ctx slot.Mir.sty then
            match value_oblig st v with
            | Live _ as o -> o
            | Maybe_live _ as o -> o
            | No_oblig | Consumed ->
                Live
                  { ospan = span; oname = slot.Mir.sname; oty = slot.Mir.sty }
          else No_oblig
        in
        let st = consume_value ctx st v span in
        set_slot st slot.Mir.sid { init = Init; oblig }
    | Mir.Call (callee, args, _) ->
        let path =
          Option.value
            (List.assoc_opt callee.Mir.vid ctx.fn_refs)
            ~default:[ callee_name callee [] ]
        in
        let last = match List.rev path with x :: _ -> x | [] -> "" in
        ignore last;
        (* Every must-consume argument is consumed by the call:
           join/detach/close consume by design (D-CON-2/D-CON-15);
           passing to any other callee is a move/transfer. *)
        List.fold_left (fun acc arg -> consume_value ctx acc arg span) st args
    | Mir.Store_ptr (addr, v) ->
        if List.mem addr.Mir.vid st.global_addrs && must_consume ctx v.Mir.vty
        then
          report ctx
            (diag "E0501" span
               "must-consume value stored in a mutable global is never \
                consumed (D-CTL-9)");
        consume_value ctx st v span
    | Mir.Aggregate (_, vs) ->
        List.fold_left (fun acc v -> consume_value ctx acc v span) st vs
    | Mir.Make_error_union (v, _) | Mir.Make_optional (Some v) ->
        consume_value ctx st v span
    | Mir.Extract (v, _)
    | Mir.Unwrap_error v
    | Mir.Unwrap_optional v
    | Mir.Load_ptr v -> (
        (* Moving a must-consume payload out consumes the container
           slot it was loaded from, so a second extraction is caught. *)
        match instr.Mir.iresult with
        | Some result when must_consume ctx result.Mir.vty ->
            (match List.assoc_opt v.Mir.vid st.origins with
            | Some sid -> (
                match (slot_state st sid).oblig with
                | Consumed ->
                    report ctx
                      (diag "E0502" span
                         "must-consume payload already moved out of its \
                          container (D-CTL-9)")
                | Live _ | Maybe_live _ | No_oblig -> ())
            | None -> ());
            consume_value ctx st v span
        | Some _ | None ->
            check_value_use ctx st v span;
            st)
    | _ ->
        List.iter
          (fun v -> check_value_use ctx st v span)
          (operands_of instr.Mir.idesc);
        st
  in
  match instr.Mir.iresult with
  | Some result when must_consume ctx result.Mir.vty -> (
      let oblig =
        match instr.Mir.idesc with
        | Mir.Load slot -> (slot_state st slot.Mir.sid).oblig
        | Mir.Zero _ | Mir.Null -> No_oblig
        | _ ->
            Live
              { ospan = span; oname = result.Mir.vname; oty = result.Mir.vty }
      in
      (* Load already moved the obligation out of the slot above;
         recover it from the pre-transfer state via result origin. *)
      let oblig =
        match instr.Mir.idesc with
        | Mir.Load slot -> (
            match (slot_state st slot.Mir.sid).oblig with
            | (Live _ | Maybe_live _) as o -> o
            | No_oblig | Consumed -> (
                match oblig with
                | Live _ | Maybe_live _ -> oblig
                | No_oblig | Consumed ->
                    Live
                      {
                        ospan = slot.Mir.sspan;
                        oname = slot.Mir.sname;
                        oty = slot.Mir.sty;
                      }))
        | _ -> oblig
      in
      let st = set_value st result oblig in
      match instr.Mir.idesc with
      | Mir.Load slot ->
          {
            st with
            origins =
              (result.Mir.vid, slot.Mir.sid)
              :: List.remove_assoc result.Mir.vid st.origins;
          }
      | Mir.Global_ref _ ->
          { st with global_addrs = result.Mir.vid :: st.global_addrs }
      | Mir.Field_addr (base, _) | Mir.Index_addr (base, _) ->
          if List.mem base.Mir.vid st.global_addrs then
            { st with global_addrs = result.Mir.vid :: st.global_addrs }
          else st
      | _ -> st)
  | Some result -> (
      match instr.Mir.idesc with
      | Mir.Load slot ->
          {
            st with
            origins =
              (result.Mir.vid, slot.Mir.sid)
              :: List.remove_assoc result.Mir.vid st.origins;
          }
      | Mir.Global_ref _ ->
          { st with global_addrs = result.Mir.vid :: st.global_addrs }
      | Mir.Field_addr (base, _) | Mir.Index_addr (base, _) ->
          if List.mem base.Mir.vid st.global_addrs then
            { st with global_addrs = result.Mir.vid :: st.global_addrs }
          else st
      | _ -> st)
  | None -> st

let check_exits ctx st (fn : Mir.fn) term =
  let span = term.Mir.tspan in
  let returned_vid =
    match term.Mir.tdesc with
    | Mir.Return (Some v) -> Some v.Mir.vid
    | _ -> None
  in
  let panic_path =
    match term.Mir.tdesc with
    | Mir.Trap _ | Mir.Resume_panic -> true
    | _ -> false
  in
  let report_oblig o where =
    let is_join_handle =
      match o.oty with Hir.Ty_join_handle _ -> true | _ -> false
    in
    (* Unwind implicitly joins JoinHandle (D-CON-2); CancelSource
       relies on defer close() in the cleanup chain. *)
    if not (panic_path && is_join_handle) then
      report ctx
        (diag "E0501" span
           (Printf.sprintf
              "%s `%s` not consumed on %s path (created at byte %d; \
               join/detach or close it, D-CTL-9 must-consume)"
              (ty_name o.oty) o.oname where o.ospan.Span.start_off))
  in
  let returned_slot =
    match returned_vid with
    | Some vid -> List.assoc_opt vid st.origins
    | None -> None
  in
  List.iter
    (fun slot ->
      if Some slot.Mir.sid <> returned_slot then
        match (slot_state st slot.Mir.sid).oblig with
        | Live o | Maybe_live o -> report_oblig o "exit"
        | No_oblig | Consumed -> ())
    fn.Mir.fslots;
  List.iter
    (fun (vid, oblig) ->
      if Some vid <> returned_vid then
        match oblig with
        | Live o | Maybe_live o ->
            let origin_live =
              match List.assoc_opt vid st.origins with
              | Some sid -> (
                  match (slot_state st sid).oblig with
                  | Live o2 | Maybe_live o2 -> o2.ospan = o.ospan
                  | Consumed -> true
                  | No_oblig -> false)
              | None -> false
            in
            if not origin_live then report_oblig o "exit"
        | No_oblig | Consumed -> ())
    st.values

let transfer_terminator ctx st fn term =
  (match term.Mir.tdesc with
  | Mir.Return _ | Mir.Trap _ | Mir.Resume_panic -> check_exits ctx st fn term
  | Mir.Jump _ | Mir.Branch _ | Mir.Switch _ -> ());
  st

let edge_state decls st args params =
  List.fold_left2
    (fun acc arg param ->
      let oblig = value_oblig acc arg in
      let acc = set_value acc arg Consumed in
      if Mir.is_must_consume_ty_in decls param.Mir.vty then
        match oblig with
        | Live _ | Maybe_live _ -> set_value acc param oblig
        | No_oblig | Consumed ->
            set_value acc param
              (Live
                 {
                   ospan = param.Mir.vspan;
                   oname = param.Mir.vname;
                   oty = param.Mir.vty;
                 })
      else acc)
    st args params

let check_fn target decls (fn : Mir.fn) =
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
  let entry_state =
    List.fold_left
      (fun st param ->
        if Mir.is_must_consume_ty_in decls param.Mir.vty then
          set_value st param
            (Live
               {
                 ospan = param.Mir.vspan;
                 oname = param.Mir.vname;
                 oty = param.Mir.vty;
               })
        else st)
      empty_state fn.Mir.fparams
  in
  let in_states = ref [] in
  let get_in bid = List.assoc_opt bid !in_states in
  let set_in bid s =
    in_states := (bid, s) :: List.remove_assoc bid !in_states
  in
  (match fn.Mir.fblocks with
  | entry :: _ -> set_in entry.Mir.bid entry_state
  | [] -> ());
  let run_block collect block =
    let ctx = { fn_refs; decls; collect; diags = [] } in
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
    let st = transfer_terminator ctx st fn block.Mir.bterm in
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
                edge_state decls base_state args succ.Mir.bparams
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
  let diags =
    List.concat_map
      (fun block ->
        match get_in block.Mir.bid with
        | None -> []
        | Some _ ->
            let _, d, _ = run_block true block in
            d)
      fn.Mir.fblocks
  in
  (* Reachability (D-CTL-7). *)
  let reachable = ref [] in
  let rec visit bid =
    if not (List.mem bid !reachable) then (
      reachable := bid :: !reachable;
      match List.assoc_opt bid blocks_by_id with
      | None -> ()
      | Some block ->
          List.iter visit (Mir.successors block.Mir.bterm.Mir.tdesc);
          List.iter
            (fun i -> match i.Mir.iunwind with Some b -> visit b | None -> ())
            block.Mir.binstrs)
  in
  (match fn.Mir.fblocks with entry :: _ -> visit entry.Mir.bid | [] -> ());
  let unreachable_diags =
    List.concat_map
      (fun block ->
        if List.mem block.Mir.bid !reachable then []
        else
          match
            List.find_map
              (fun instr ->
                match instr.Mir.idesc with
                | Mir.Zero _ | Mir.Alloca _ | Mir.Convert _ -> None
                | _ ->
                    let severity, code =
                      match target.Target.mode with
                      | Target.Debug -> (Diagnostic.Warning, "W0503")
                      | Target.Release_safe | Target.Release_fast
                      | Target.Release_small ->
                          (Diagnostic.Error, "E0503")
                    in
                    Some
                      {
                        Diagnostic.severity;
                        code;
                        message =
                          "unreachable code (D-CTL-7, flow-proven by D-CTL-9)";
                        span = instr.Mir.ispan;
                      })
              block.Mir.binstrs
          with
          | Some d -> [ d ]
          | None -> [])
      fn.Mir.fblocks
  in
  diags @ unreachable_diags

let check target (m : Mir.module_) =
  let diags =
    List.sort_uniq
      (fun a b ->
        compare
          (a.Diagnostic.code, a.Diagnostic.message, a.Diagnostic.span)
          (b.Diagnostic.code, b.Diagnostic.message, b.Diagnostic.span))
      (List.concat_map
         (fun fn ->
           if fn.Mir.fhas_body then check_fn target m.Mir.mdecls fn else [])
         m.Mir.mfns)
  in
  let errors =
    List.filter (fun d -> d.Diagnostic.severity = Diagnostic.Error) diags
  in
  match errors with [] -> Ok diags | _ -> Error diags
