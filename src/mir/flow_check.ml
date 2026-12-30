open Va_base
open Va_hir
open Flow_check_transfer

let rec ty_contains_join_handle (ty : Hir.ty) =
  match ty with
  | Hir.Ty_join_handle _ -> true
  | Hir.Ty_tuple ts | Hir.Ty_union ts -> List.exists ty_contains_join_handle ts
  | Hir.Ty_optional t
  | Hir.Ty_slice (t, _)
  | Hir.Ty_array (_, t)
  | Hir.Ty_pointer t
  | Hir.Ty_many_pointer t
  | Hir.Ty_range t ->
      ty_contains_join_handle t
  | Hir.Ty_record fields ->
      List.exists (fun (_, t, _) -> ty_contains_join_handle t) fields
  | Hir.Ty_error_union (t, _) -> ty_contains_join_handle t
  | _ -> false

let check_exits ctx st (fn : Mir.fn) term =
  let span = term.Mir.tspan in
  (match term.Mir.tdesc with
  | Mir.Return (Some v) when fn.Mir.fscope && ty_contains_join_handle v.Mir.vty
    ->
      report ctx
        (diag "E0501" span
           "a thread handle created inside `thread.scope` cannot be returned \
            from the scope, because the scope joins it when the scope ends. \
            Join it inside the scope and return the result instead")
  | _ -> ());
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
    if
      (not (panic_path && is_join_handle))
      && not (fn.Mir.fscope && is_join_handle)
    then
      report ctx
        (diag "E0501" span
           (Printf.sprintf
              "`%s` is never finished on the %s path. Finish this %s exactly \
               once, for example with `join()`, `detach()`, or `close()`"
              o.oname where (ty_name o.oty)))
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
        | Live o ->
            if
              not
                (List.exists
                   (fun (sp : Va_base.Span.t) ->
                     sp.start_off = o.ospan.start_off)
                   st.finished)
            then report_oblig o "exit"
        | Maybe_live o -> report_oblig o "exit"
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
            let slot_covers =
              List.exists
                (fun slot ->
                  match (slot_state st slot.Mir.sid).oblig with
                  | Live o2 | Maybe_live o2 -> o2.ospan = o.ospan
                  | Consumed -> false
                  | No_oblig -> false)
                fn.Mir.fslots
            in
            if
              (not origin_live) && (not slot_covers)
              && not
                   (List.exists
                      (fun (sp : Va_base.Span.t) ->
                        sp.start_off = o.ospan.start_off)
                      (st.finished @ st.covered))
            then report_oblig o "exit"
        | No_oblig | Consumed -> ())
    st.values

let transfer_terminator ctx st fn term =
  (match term.Mir.tdesc with
  | Mir.Return _ -> check_exits ctx st fn term
  | Mir.Trap _ -> ()
  | Mir.Jump _ | Mir.Branch _ | Mir.Switch _ | Mir.Resume_panic -> ());
  st

let edge_state decls st args params =
  List.fold_left2
    (fun acc arg param ->
      let oblig = value_oblig acc arg in
      let acc = set_value acc arg Consumed in
      if Mir.is_must_consume_ty_in decls param.Mir.vty then
        match oblig with
        | Live _ | Maybe_live _ -> set_value acc param oblig
        | No_oblig | Consumed -> acc
      else acc)
    st args params

(* Summary: parameter indices a function writes a must-consume value
   through (out-parameters). Derived by tracking which parameter each
   Store_ptr address originates from. *)
let param_derived decls (fn : Mir.fn) =
  let param_index =
    List.mapi (fun i (param : Mir.value) -> (param.Mir.vid, i)) fn.Mir.fparams
  in
  let slot_param = ref [] in
  let value_param = ref param_index in
  let instrs =
    List.concat_map (fun (b : Mir.block) -> b.Mir.binstrs) fn.Mir.fblocks
  in
  for _ = 1 to 4 do
    List.iter
      (fun (instr : Mir.instr) ->
        match (instr.Mir.idesc, instr.Mir.iresult) with
        | Mir.Store (slot, v), _ -> (
            match List.assoc_opt v.Mir.vid !value_param with
            | Some i ->
                slot_param :=
                  (slot.Mir.sid, i)
                  :: List.remove_assoc slot.Mir.sid !slot_param
            | None -> ())
        | Mir.Load slot, Some result -> (
            match List.assoc_opt slot.Mir.sid !slot_param with
            | Some i ->
                value_param :=
                  (result.Mir.vid, i)
                  :: List.remove_assoc result.Mir.vid !value_param
            | None -> ())
        | (Mir.Convert (v, _) | Mir.Field_addr (v, _)), Some result -> (
            match List.assoc_opt v.Mir.vid !value_param with
            | Some i ->
                value_param :=
                  (result.Mir.vid, i)
                  :: List.remove_assoc result.Mir.vid !value_param
            | None -> ())
        | _ -> ())
      instrs
  done;
  ( List.sort_uniq compare
      (List.filter_map
         (fun (instr : Mir.instr) ->
           match instr.Mir.idesc with
           | Mir.Store_ptr (addr, v)
             when Mir.is_must_consume_ty_in decls v.Mir.vty ->
               List.assoc_opt addr.Mir.vid !value_param
           | _ -> None)
         instrs),
    List.map fst !value_param )

let out_param_summary decls fn = fst (param_derived decls fn)

let check_fn target decls out_params (fn : Mir.fn) =
  let fn_refs =
    List.concat_map
      (fun block ->
        List.filter_map
          (fun instr ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | (Mir.Fn_ref path | Mir.Fn_value path), Some result ->
                Some (result.Mir.vid, path)
            | _ -> None)
          block.Mir.binstrs)
      fn.Mir.fblocks
  in
  let blocks_by_id = List.map (fun b -> (b.Mir.bid, b)) fn.Mir.fblocks in
  let entry_state =
    (* Sync method receivers borrow: the caller keeps the obligation.
       Only deinit/close consume their receiver. The fs and process
       packages likewise borrow their handle parameter inside the
       package: close and wait consume at the call site, and the
       obligation is the caller's until then. *)
    let borrow_receiver =
      let base = fn.Mir.fname in
      List.exists
        (fun prefix -> String.starts_with ~prefix base)
        [
          "Mutex$";
          "RwLock$";
          "Frozen$";
          "Sender$";
          "Receiver$";
          "Once$";
          "OnceValue$";
          "Semaphore$";
          "WaitGroup$";
          "Condvar$";
          "BytesSender$";
          "BytesReceiver$";
          "fs.";
          "process.";
        ]
      (* deinit/close consume the receiver at the call site; inside
         the body the receiver obligation is the finish itself. *)
    in
    List.fold_left
      (fun st param ->
        if
          Mir.is_must_consume_ty_in decls param.Mir.vty
          && not
               (borrow_receiver
               && (param.Mir.vname = "self" || param.Mir.vname = "cond"))
        then
          set_value st param
            (Live
               {
                 ospan = param.Mir.vspan;
                 oname = param.Mir.vname;
                 oty = param.Mir.vty;
                 odepth = 0;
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
    let borrow_receiver =
      let base = fn.Mir.fname in
      List.exists
        (fun prefix -> String.starts_with ~prefix base)
        [
          "Mutex$";
          "RwLock$";
          "Frozen$";
          "Sender$";
          "Receiver$";
          "Once$";
          "OnceValue$";
          "Semaphore$";
          "WaitGroup$";
          "Condvar$";
          "BytesSender$";
          "BytesReceiver$";
          "fs.";
          "process.";
        ]
    in
    let ctx =
      {
        fn_refs;
        decls;
        collect;
        diags = [];
        out_params;
        borrow_receiver;
        channel_internal =
          List.exists
            (fun prefix -> String.starts_with ~prefix fn.Mir.fname)
            [ "Sender$"; "Receiver$"; "channel_" ];
        param_values = snd (param_derived decls fn);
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
    let st = transfer_terminator ctx st fn block.Mir.bterm in
    (st, ctx.diags, !unwind_edges)
  in
  let propagate block out_state unwind_states =
    (* Branch refinement: on the true edge of an [is_error]/[is_null]
       test the tested union/optional holds its error/null form, so
       no handle obligation is live there. The false edge keeps it. *)
    let discharge_on_true cond =
      let defs =
        List.filter_map
          (fun instr ->
            match instr.Mir.iresult with
            | Some result -> Some (result.Mir.vid, instr.Mir.idesc)
            | None -> None)
          block.Mir.binstrs
      in
      let rec operand_of vid negated =
        match List.assoc_opt vid defs with
        | Some (Mir.Is_error v) | Some (Mir.Is_null v) ->
            Some (v.Mir.vid, negated)
        | Some (Mir.Intrinsic ("is_error", _, _, [ v ])) ->
            Some (v.Mir.vid, negated)
        | Some (Mir.Unary (Va_syntax.Ast.Not, v)) ->
            operand_of v.Mir.vid (not negated)
        | _ -> None
      in
      operand_of cond.Mir.vid false
    in
    let edges =
      match block.Mir.bterm.Mir.tdesc with
      | Mir.Jump (bid, args) -> [ (bid, args, out_state) ]
      | Mir.Branch (cond, t, targs, e, eargs) -> (
          match discharge_on_true cond with
          | Some (vid, false) ->
              [ (t, targs, discharge_value_id out_state vid); (e, eargs, out_state) ]
          | Some (vid, true) ->
              [ (t, targs, out_state); (e, eargs, discharge_value_id out_state vid) ]
          | None -> [ (t, targs, out_state); (e, eargs, out_state) ])
      | Mir.Switch (_, cases, default) ->
          List.map (fun (_, bid) -> (bid, [], out_state)) cases
          @ [ (default, [], out_state) ]
      | Mir.Return _ | Mir.Trap _ | Mir.Resume_panic -> []
    in
    let unwind_edges =
      List.map (fun (bid, _) -> (bid, [], out_state)) unwind_states
    in
    List.fold_left
      (fun changed (bid, args, edge_out) ->
        match List.assoc_opt bid blocks_by_id with
        | None -> changed
        | Some succ -> (
            let base_state =
              match List.assoc_opt bid unwind_states with
              | Some s when args = [] -> s
              | _ -> edge_out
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
  (* A parameter retaining a resource handle inside an optional,
     error union, or aggregate containing one is the same untracked
     storage as a retained local binding. A bare handle parameter is
     a by-value transfer and stays legal. *)
  let diags =
    List.filter_map
      (fun (param : Mir.value) ->
        if
          Mir.contains_retained_handle_form_in decls param.Mir.vty
          &&
          match param.Mir.vty with
          | Hir.Ty_optional _ | Hir.Ty_error_union _ ->
              (* The entry store into the parameter slot already
                    reports the direct form. *)
              false
          | _ -> true
        then
          Some
            (Flow_check_transfer.storage_diag param.Mir.vspan
               "a parameter as an optional or error union" param.Mir.vty)
        else None)
      fn.Mir.fparams
    @ diags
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
                      match target.Target.optimize with
                      | Target.Debug -> (Diagnostic.Warning, "W0503")
                      | Target.Release_safe | Target.Release_fast
                      | Target.Release_small ->
                          (Diagnostic.Error, "E0503")
                    in
                    Some
                      (match severity with
                      | Diagnostic.Warning ->
                          Diagnostic.warning ~code ~span:instr.Mir.ispan
                            "unreachable code"
                      | _ ->
                          Diagnostic.error ~code ~span:instr.Mir.ispan
                            "unreachable code"))
              block.Mir.binstrs
          with
          | Some d -> [ d ]
          | None -> [])
      fn.Mir.fblocks
  in
  diags @ unreachable_diags

let check target (m : Mir.module_) =
  let out_params =
    List.map
      (fun (fn : Mir.fn) -> (fn.Mir.fname, out_param_summary m.Mir.mdecls fn))
      m.Mir.mfns
  in
  let diags =
    List.sort_uniq
      (fun a b ->
        compare
          (a.Diagnostic.code, a.Diagnostic.message, a.Diagnostic.span)
          (b.Diagnostic.code, b.Diagnostic.message, b.Diagnostic.span))
      (List.concat_map
         (fun fn ->
           if fn.Mir.fhas_body then check_fn target m.Mir.mdecls out_params fn
           else [])
         m.Mir.mfns)
  in
  let errors =
    List.filter (fun d -> d.Diagnostic.severity = Diagnostic.Error) diags
  in
  match errors with [] -> Ok diags | _ -> Error diags
