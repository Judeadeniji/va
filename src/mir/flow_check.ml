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
  (* A conditional insertion definition hands its [value]
     parameter back to the caller on a failure return, so that
     slot owes no finish on that path. On a success return the
     value must already be stored in the container. *)
  let hand_back_slot =
    match conditional_op_of_name fn.Mir.fname with
    | None -> None
    | Some _ ->
        let defs =
          List.concat_map
            (fun (block : Mir.block) ->
              List.filter_map
                (fun instr ->
                  match instr.Mir.iresult with
                  | Some result -> Some (result.Mir.vid, instr.Mir.idesc)
                  | None -> None)
                block.Mir.binstrs)
            fn.Mir.fblocks
        in
        let value_slot =
          List.find_map
            (fun slot ->
              if slot.Mir.sname = "value" then Some slot.Mir.sid else None)
            fn.Mir.fslots
        in
        let failure_return =
          match term.Mir.tdesc with
          | Mir.Return (Some v) -> (
              match List.assoc_opt v.Mir.vid defs with
              | Some (Mir.Make_error_union (_, true)) -> true
              | Some (Mir.Convert (u, _)) -> (
                  match u.Mir.vty with
                  | Hir.Ty_error | Hir.Ty_named _ -> true
                  | Hir.Ty_error_union _ ->
                      (* Converting a propagated error union on the
                         [is_error] true edge: branch refinement has
                         discharged the tested value there. *)
                      value_oblig st u = No_oblig || value_oblig st u = Consumed
                  | _ -> false)
              | Some (Mir.Call _) ->
                  (* Forwarding a conditional call result forwards
                     the hand-back to this caller. Returning a
                     propagated failure call result with [value]
                     still live is the same hand-back. *)
                  (match (value_slot, v.Mir.vty) with
                    | Some sid, Hir.Ty_error_union _ -> (
                        match (slot_state st sid).oblig with
                        | Live _ -> true
                        | _ -> false)
                    | _ -> false)
                  || List.exists
                       (fun c ->
                         c.c_result = v.Mir.vid
                         &&
                         match
                           List.find_opt
                             (fun slot -> slot.Mir.sid = c.c_slot)
                             fn.Mir.fslots
                         with
                         | Some slot -> slot.Mir.sname = "value"
                         | None -> false)
                       st.conditionals
              | Some (Mir.Const (Hir.Lit_bool, "false")) -> true
              | Some (Mir.Load _) -> (
                  (* The result reached the return through cleanup:
                     a still-live [value] on an error-union return
                     is the failure hand-back. A success return
                     built in place is [Make_error_union] above and
                     still reports a live value. *)
                  match (value_slot, v.Mir.vty) with
                  | Some sid, Hir.Ty_error_union _ -> (
                      match (slot_state st sid).oblig with
                      | Live _ -> true
                      | _ -> false)
                  | _ -> false)
              | _ -> false)
          | _ -> false
        in
        (* Success and failure edges joined through cleanup leave
           [value] maybe-live at a return of the result the caller
           checks: consumed on success, handed back on failure.
           A plain live value at such a return is still a leak on
           the success path and is reported. *)
        let joined_maybe =
          match (value_slot, term.Mir.tdesc) with
          | Some sid, Mir.Return (Some v) -> (
              match (slot_state st sid).oblig with
              | Maybe_live _ -> (
                  match v.Mir.vty with
                  | Hir.Ty_error_union _ | Hir.Ty_bool -> true
                  | _ -> false)
              | _ -> false)
          | _ -> false
        in
        if failure_return || joined_maybe then value_slot else None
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
        (diag "E0501"
           (match
              List.find_opt
                (fun c -> c.c_oblig.oid = o.oid && not c.c_resolved)
                st.conditionals
            with
           | Some c -> c.c_span
           | None -> span)
           (if
              List.exists
                (fun c -> c.c_oblig.oid = o.oid && not c.c_resolved)
                st.conditionals
            then
              Printf.sprintf
                "`%s` may still be yours if insertion failed, and the result \
                 was never checked on this path. Check the result: on failure \
                 `%s` is still yours to finish exactly once, on success the \
                 container owns it"
                o.oname o.oname
            else if Mir.contains_allocator_owner_ty_in ctx.decls o.oty then
              Printf.sprintf
                "`%s` is never finished on the %s path. Finish this %s exactly \
                 once with `unsafe { %s.deinit() }`, or transfer it to the \
                 caller by returning it"
                o.oname where (ty_name o.oty) o.oname
            else
              match
                Flow_check_mc.finisher_sigs_of ctx.mc ctx.decls ctx.module_name
                  o.oty
              with
              | Some sigs ->
                  Printf.sprintf
                    "`%s` is never finished on the %s path. Finish this %s \
                     exactly once using one of: %s, or transfer it to the \
                     caller by returning it"
                    o.oname where (ty_name o.oty)
                    (String.concat "; "
                       (List.map (fun sg -> "`" ^ sg ^ "`") sigs))
              | None ->
                  Printf.sprintf
                    "`%s` is never finished on the %s path. Finish this %s \
                     exactly once, or transfer it to the caller by returning \
                     it"
                    o.oname where (ty_name o.oty)))
  in
  let returned_slot =
    match returned_vid with
    | Some vid -> List.assoc_opt vid st.origins
    | None -> None
  in
  (* A value scheduled by [defer] is finished by the cleanup on
     this exit, so returning it would hand the caller a second
     owner of the same obligation. [errdefer] cleanup does not
     run on a success return, so returning it is the transfer
     that discharges the obligation. *)
  (match (term.Mir.tdesc, returned_vid) with
  | Mir.Return (Some v), Some vid
    when Flow_check_mc.must_consume_in ctx.mc ctx.decls ctx.module_name
           v.Mir.vty -> (
      let root_sid =
        match List.assoc_opt vid st.extracted with
        | Some (sid, _, _, _) -> Some sid
        | None -> returned_slot
      in
      match root_sid with
      | Some sid
        when (slot_state st sid).deferred = Deferred
             || (slot_state st sid).deferred = Cleanup_deferred ->
          report ctx
            (diag "E0502" span
               (Printf.sprintf
                  "`%s` is already scheduled to be finished by a `defer`, so \
                   it cannot also be returned here"
                  v.Mir.vname))
      | _ -> ())
  | _ -> ());
  (match (term.Mir.tdesc, returned_slot) with
  | Mir.Return (Some v), Some sid
    when (slot_state st sid).pinned
         (* Aggregate, optional, and error-union returns were
            already pin-checked where the value was built. *)
         && Mir.is_allocator_owner_ty v.Mir.vty ->
      report ctx (pin_diag span v.Mir.vname v.Mir.vty)
  | _ -> ());
  List.iter
    (fun slot ->
      if
        (* The errdefer snapshot is the cleanup copy; the origin
           binding carries the obligation on the success path. *)
        (not (String.ends_with ~suffix:".errdefer" slot.Mir.sname))
        && Some slot.Mir.sid <> hand_back_slot
        && Some slot.Mir.sid <> returned_slot
        && not
             (match returned_vid with
             | Some vid ->
                 Flow_check_transfer.return_covers_slot ctx st vid slot.Mir.sid
             | None -> false)
      then
        match (slot_state st slot.Mir.sid).oblig with
        | Live o ->
            if not (List.mem o.oid st.finished) then report_oblig o "exit"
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
                  | Live o2 | Maybe_live o2 -> o2.oid = o.oid
                  | Consumed -> true
                  | No_oblig -> false)
              | None -> false
            in
            let slot_covers =
              List.exists
                (fun slot ->
                  match (slot_state st slot.Mir.sid).oblig with
                  | Live o2 | Maybe_live o2 -> o2.oid = o.oid
                  | Consumed -> false
                  | No_oblig -> false)
                fn.Mir.fslots
            in
            if
              (not origin_live) && (not slot_covers)
              && not (List.mem o.oid (st.finished @ st.covered))
            then report_oblig o "exit"
        | No_oblig | Consumed -> ())
    st.values

let transfer_terminator ctx st fn term =
  (match term.Mir.tdesc with
  | Mir.Return _ -> check_exits ctx st fn term
  | Mir.Trap _ -> ()
  | Mir.Jump _ | Mir.Branch _ | Mir.Switch _ | Mir.Resume_panic -> ());
  st

let edge_state mc decls module_name st args params =
  List.fold_left2
    (fun acc arg param ->
      let oblig = value_oblig acc arg in
      let acc = set_value acc arg Consumed in
      if Flow_check_mc.must_consume_in mc decls module_name param.Mir.vty then
        match oblig with
        | Live _ | Maybe_live _ -> set_value acc param oblig
        | No_oblig | Consumed -> acc
      else acc)
    st args params

(* Summary: parameter indices a function writes a must-consume value
   through (out-parameters). Derived by tracking which parameter each
   Store_ptr address originates from. *)
let param_derived mc decls module_name (fn : Mir.fn) =
  let param_index =
    List.mapi (fun i (param : Mir.value) -> (param.Mir.vid, i)) fn.Mir.fparams
  in
  let slot_param = ref [] in
  let slot_exact = ref [] in
  let value_param = ref param_index in
  let value_exact = ref param_index in
  let instrs =
    List.concat_map (fun (b : Mir.block) -> b.Mir.binstrs) fn.Mir.fblocks
  in
  for _ = 1 to 4 do
    List.iter
      (fun (instr : Mir.instr) ->
        match (instr.Mir.idesc, instr.Mir.iresult) with
        | Mir.Store (slot, v), _ -> (
            (match List.assoc_opt v.Mir.vid !value_param with
            | Some i ->
                slot_param :=
                  (slot.Mir.sid, i)
                  :: List.remove_assoc slot.Mir.sid !slot_param
            | None -> ());
            match List.assoc_opt v.Mir.vid !value_exact with
            | Some i ->
                slot_exact :=
                  (slot.Mir.sid, i)
                  :: List.remove_assoc slot.Mir.sid !slot_exact
            | None -> ())
        | Mir.Load slot, Some result -> (
            (match List.assoc_opt slot.Mir.sid !slot_param with
            | Some i ->
                value_param :=
                  (result.Mir.vid, i)
                  :: List.remove_assoc result.Mir.vid !value_param
            | None -> ());
            match List.assoc_opt slot.Mir.sid !slot_exact with
            | Some i ->
                value_exact :=
                  (result.Mir.vid, i)
                  :: List.remove_assoc result.Mir.vid !value_exact
            | None -> ())
        | Mir.Convert (v, _), Some result -> (
            (match List.assoc_opt v.Mir.vid !value_param with
            | Some i ->
                value_param :=
                  (result.Mir.vid, i)
                  :: List.remove_assoc result.Mir.vid !value_param
            | None -> ());
            match List.assoc_opt v.Mir.vid !value_exact with
            | Some i ->
                value_exact :=
                  (result.Mir.vid, i)
                  :: List.remove_assoc result.Mir.vid !value_exact
            | None -> ())
        | Mir.Field_addr (v, _), Some result -> (
            (* A field address derived from a parameter is not the
               parameter itself: writing a field through a pointer
               receiver does not overwrite the caller's whole
               obligation the way an out-parameter write does. *)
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
             when Flow_check_mc.must_consume_in mc decls module_name v.Mir.vty
             ->
               List.assoc_opt addr.Mir.vid !value_exact
           | _ -> None)
         instrs),
    List.map fst !value_param )

let out_param_summary mc decls module_name fn =
  fst (param_derived mc decls module_name fn)

let check_fn target module_name mc decls out_params (fn : Mir.fn) =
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
  let borrow_loads, borrow_extracts =
    let instrs =
      List.concat_map (fun block -> block.Mir.binstrs) fn.Mir.fblocks
    in
    let candidates =
      List.filter_map
        (fun instr ->
          match (instr.Mir.idesc, instr.Mir.iresult) with
          | (Mir.Load_ptr _ | Mir.Extract _), Some result
            when Flow_check_mc.must_consume_in mc decls module_name
                   result.Mir.vty ->
              Some result.Mir.vid
          | _ -> None)
        instrs
    in
    if candidates = [] then ([], [])
    else
      let terminator_values (term : Mir.terminator) =
        match term.Mir.tdesc with
        | Mir.Jump (_, values) -> values
        | Mir.Branch (cond, _, then_values, _, else_values, _) ->
            cond :: (then_values @ else_values)
        | Mir.Switch (value, _, _) -> [ value ]
        | Mir.Return (Some value) -> [ value ]
        | Mir.Return None | Mir.Trap _ | Mir.Resume_panic -> []
      in
      let counts =
        let bump acc vid =
          if List.mem vid candidates then
            (vid, Option.value (List.assoc_opt vid acc) ~default:0 + 1)
            :: List.remove_assoc vid acc
          else acc
        in
        let acc =
          List.fold_left
            (fun acc instr ->
              List.fold_left
                (fun acc v -> bump acc v.Mir.vid)
                acc
                (Flow_check_operands.operands_of instr.Mir.idesc))
            [] instrs
        in
        List.fold_left
          (fun acc block ->
            List.fold_left
              (fun acc v -> bump acc v.Mir.vid)
              acc
              (terminator_values block.Mir.bterm))
          acc fn.Mir.fblocks
      in
      let borrowed =
        List.concat_map
          (fun instr ->
            match instr.Mir.idesc with
            | Mir.Call (callee, args, _) ->
                let path =
                  Mir.normalize_stdlib_path
                    (Option.value
                       (List.assoc_opt callee.Mir.vid fn_refs)
                       ~default:[ callee.Mir.vname ])
                in
                let last = match List.rev path with x :: _ -> x | [] -> "" in
                List.filter_map
                  (fun (arg_index, arg) ->
                    if
                      List.mem arg.Mir.vid candidates
                      && (Flow_check_mc.classify_call mc decls module_name path
                            args arg_index arg.Mir.vty
                          = Flow_check_mc.Borrow
                         || borrows_handle path last arg_index arg.Mir.vty)
                    then Some arg.Mir.vid
                    else None)
                  (List.mapi (fun i arg -> (i, arg)) args)
            | _ -> [])
          instrs
      in
      let borrowed_once =
        List.filter
          (fun vid ->
            List.assoc_opt vid counts = Some 1 && List.mem vid borrowed)
          candidates
      in
      let is_extract vid =
        List.exists
          (fun instr ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | Mir.Extract _, Some result -> result.Mir.vid = vid
            | _ -> false)
          instrs
      in
      ( List.filter (fun vid -> not (is_extract vid)) borrowed_once,
        List.filter is_extract borrowed_once )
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
        let entry =
          if param.Mir.vname = "self" then
            Flow_check_mc.classify_entry mc decls module_name fn param.Mir.vty
          else Flow_check_mc.Entry_normal
        in
        let receiver_discharge =
          match entry with
          | Flow_check_mc.Entry_borrow -> true
          | Flow_check_mc.Entry_finish ->
              (* The finisher discharges the outer obligation by
                 declaration; nested field obligations stay live and
                 must be finished or transferred inside. *)
              not
                (Flow_check_mc.has_nested_obligation mc decls module_name
                   param.Mir.vty)
          | Flow_check_mc.Entry_normal -> false
        in
        if
          Flow_check_mc.must_consume_in mc decls module_name param.Mir.vty
          && (not receiver_discharge)
          && not
               (borrow_receiver
               && (param.Mir.vname = "self" || param.Mir.vname = "cond"))
        then
          set_value st param
            (Live
               {
                 oid = "v" ^ string_of_int param.Mir.vid;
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
    let borrow_receiver =
      borrow_receiver
      || List.exists
           (fun (param : Mir.value) ->
             param.Mir.vname = "self"
             && Flow_check_mc.classify_entry mc decls module_name fn
                  param.Mir.vty
                <> Flow_check_mc.Entry_normal)
           fn.Mir.fparams
    in
    let ctx =
      {
        fn_refs;
        decls;
        mc;
        module_name;
        collect;
        diags = [];
        out_params;
        borrow_receiver;
        container_internal =
          (* A container or sync payload body, identified by the
             defining module digest in the instantiation name (or
             the module path prefix on a concrete method), never by
             the owner name alone: a user type named [List] in
             another module carries a different digest. *)
          (let last =
             match List.rev (String.split_on_char '.' fn.Mir.fname) with
             | segment :: _ -> segment
             | [] -> fn.Mir.fname
           in
           let hashes =
             List.map
               (fun m -> String.sub (Digest.to_hex (Digest.string m)) 0 8)
               [
                 "collections/src/list.va";
                 "collections/src/map.va";
                 "collections/src/string.va";
                 "sync/src/mutex.va";
                 "sync/src/rwlock.va";
                 "sync/src/channel.va";
               ]
           in
           match String.split_on_char '$' last with
           | owner :: _method :: hash :: _
             when List.mem hash hashes
                  && List.mem owner
                       [
                         "List";
                         "Map";
                         "String";
                         "Mutex";
                         "RwLock";
                         "Sender";
                         "Receiver";
                         "Channel";
                         "UnboundedChannel";
                       ] ->
               true
           | helper :: hash :: _
             when List.mem hash hashes
                  && List.exists
                       (fun prefix -> String.starts_with ~prefix helper)
                       [
                         "list_";
                         "map_";
                         "mutex_";
                         "rwlock_";
                         "channel_";
                         "sender_";
                         "receiver_";
                         "empty_retired_";
                         "send_error";
                       ] ->
               true
           | _ ->
               List.exists
                 (fun prefix -> String.starts_with ~prefix fn.Mir.fname)
                 [
                   "collections/src/list.va.";
                   "collections/src/map.va.";
                   "collections/src/string.va.";
                   "sync/src/mutex.va.";
                   "sync/src/rwlock.va.";
                   "sync/src/channel.va.";
                 ]);
        param_values = snd (param_derived mc decls module_name fn);
        borrow_loads;
        borrow_extracts;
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
      | Mir.Branch (cond, t, targs, e, eargs, _) -> (
          (* Conditional insertion: the failure edge hands the
             element back to its binding, the success edge consumes
             it. [is_error] true is failure; a boolean result true
             is success. *)
          let bool_conditional =
            let defs =
              List.filter_map
                (fun instr ->
                  match instr.Mir.iresult with
                  | Some result -> Some (result.Mir.vid, instr.Mir.idesc)
                  | None -> None)
                block.Mir.binstrs
            in
            let vid, negated =
              match List.assoc_opt cond.Mir.vid defs with
              | Some (Mir.Unary (Va_syntax.Ast.Not, v)) -> (v.Mir.vid, true)
              | _ -> (cond.Mir.vid, false)
            in
            if
              List.exists
                (fun c -> c.c_result = vid && c.c_bool)
                out_state.conditionals
            then Some (vid, negated)
            else None
          in
          match discharge_on_true cond with
          | Some (vid, false) ->
              [
                ( t,
                  targs,
                  resolve_conditional
                    (discharge_value_id out_state vid)
                    vid false );
                (e, eargs, resolve_conditional out_state vid true);
              ]
          | Some (vid, true) ->
              [
                (t, targs, resolve_conditional out_state vid true);
                ( e,
                  eargs,
                  resolve_conditional
                    (discharge_value_id out_state vid)
                    vid false );
              ]
          | None -> (
              match bool_conditional with
              | Some (vid, false) ->
                  [
                    (t, targs, resolve_conditional out_state vid true);
                    (e, eargs, resolve_conditional out_state vid false);
                  ]
              | Some (vid, true) ->
                  [
                    (t, targs, resolve_conditional out_state vid false);
                    (e, eargs, resolve_conditional out_state vid true);
                  ]
              | None -> [ (t, targs, out_state); (e, eargs, out_state) ]))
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
                edge_state mc decls module_name base_state args succ.Mir.bparams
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
          Flow_check_mc.contains_retained_form_in mc decls module_name
            param.Mir.vty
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
  let unreachable_diags = Flow_check_reach.unreachable_diags target fn in
  diags @ unreachable_diags

let check target (m : Mir.module_) =
  let out_params =
    List.map
      (fun (fn : Mir.fn) ->
        ( fn.Mir.fname,
          out_param_summary m.Mir.mmust_consume m.Mir.mdecls m.Mir.mname fn ))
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
           if fn.Mir.fhas_body then
             check_fn target m.Mir.mname m.Mir.mmust_consume m.Mir.mdecls
               out_params fn
           else [])
         m.Mir.mfns)
  in
  let errors =
    List.filter
      (fun d ->
        d.Diagnostic.severity = Diagnostic.Error && d.Diagnostic.code <> "E0503")
      diags
  in
  match errors with [] -> Ok diags | _ -> Error diags
