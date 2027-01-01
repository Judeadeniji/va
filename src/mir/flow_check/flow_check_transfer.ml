open Va_base
open Va_hir

type obligation = { ospan : Span.t; oname : string; oty : Hir.ty; odepth : int }

type oblig_state =
  | No_oblig
  | Live of obligation
  | Maybe_live of obligation
  | Consumed

type init_state = Init | Uninit | Maybe_init

type slot_state = {
  init : init_state;
  oblig : oblig_state;
  deferred : bool;
  (* An allocator view was taken from the inline owner in this
     slot, so the owner value cannot move: the view points at this
     slot. Cleared when the owner is finished or overwritten. *)
  pinned : bool;
}

type state = {
  slots : (int * slot_state) list;
  values : (int * oblig_state) list;
  origins : (int * int) list;
  global_addrs : int list;
  addr_slots : (int * int) list;
  addr_fields : (int * (int * string)) list;
  slot_depths : (int * int) list;
  scope_depth : int;
  taken : (int * string) list;
  extracted : (int * (int * string)) list;
  finished : Span.t list;
  covered : Span.t list;
  (* Value ids known to be the zero value, so storing one into an
     allocator-owner slot creates no obligation: a zero owner is
     not an owner. *)
  zero_values : int list;
}

let empty_state =
  {
    slots = [];
    values = [];
    origins = [];
    global_addrs = [];
    addr_slots = [];
    addr_fields = [];
    slot_depths = [];
    scope_depth = 0;
    taken = [];
    extracted = [];
    finished = [];
    covered = [];
    zero_values = [];
  }

let slot_state st sid =
  match List.assoc_opt sid st.slots with
  | Some s -> s
  | None ->
      { init = Uninit; oblig = No_oblig; deferred = false; pinned = false }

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
              deferred = sa.deferred && sb.deferred;
              pinned = sa.pinned || sb.pinned;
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
    addr_slots =
      List.filter (fun pair -> List.mem pair b.addr_slots) a.addr_slots;
    addr_fields =
      List.filter (fun pair -> List.mem pair b.addr_fields) a.addr_fields;
    slot_depths =
      List.filter_map
        (fun (sid, d) ->
          match List.assoc_opt sid b.slot_depths with
          | Some d2 -> Some (sid, min d d2)
          | None -> Some (sid, d))
        a.slot_depths
      @ List.filter
          (fun (sid, _) -> List.assoc_opt sid a.slot_depths = None)
          b.slot_depths;
    scope_depth = min a.scope_depth b.scope_depth;
    taken = List.sort_uniq compare (a.taken @ b.taken);
    extracted = List.filter (fun pair -> List.mem pair b.extracted) a.extracted;
    finished = List.sort_uniq compare (a.finished @ b.finished);
    covered = List.sort_uniq compare (a.covered @ b.covered);
    zero_values =
      List.filter (fun vid -> List.mem vid b.zero_values) a.zero_values;
  }

let state_equal a b =
  let norm_slots s =
    List.sort compare
      (List.map
         (fun (sid, ss) -> (sid, ss.init, ss.oblig, ss.deferred, ss.pinned))
         s.slots)
  in
  let norm_values s = List.sort compare s.values in
  norm_slots a = norm_slots b
  && norm_values a = norm_values b
  && List.sort compare a.origins = List.sort compare b.origins
  && List.sort compare a.global_addrs = List.sort compare b.global_addrs
  && List.sort compare a.addr_slots = List.sort compare b.addr_slots
  && List.sort compare a.addr_fields = List.sort compare b.addr_fields
  && List.sort compare a.slot_depths = List.sort compare b.slot_depths
  && a.scope_depth = b.scope_depth
  && List.sort compare a.zero_values = List.sort compare b.zero_values

let diag code span message = Diagnostic.error ~code ~span message
let ty_name ty = Hir_pp.ty_to_string ty

let is_bare_hardcoded ty =
  Mir.is_sync_handle_ty ty
  ||
  match ty with
  | Hir.Ty_join_handle _ -> true
  | Hir.Ty_named _ as t
    when Mir.is_package_ty "backdrop" "CancelSource" t
         || Mir.is_package_ty "backdrop" "OwnedBackdrop" t
         || Mir.is_package_ty "fs" "File" t
         || Mir.is_package_ty "fs" "FileReader" t
         || Mir.is_package_ty "fs" "FileWriter" t
         || Mir.is_package_ty "process" "Child" t
         || Mir.is_allocator_owner_ty t ->
      true
  | _ -> false

(* Sync method calls borrow their receiver (and the condvar argument
   of [wait_until]); only [deinit]/[close] consume. Callee identity:
   instantiated generic names carry the sync module digest, concrete
   methods arrive under the sync module path. *)
let sync_method_base path =
  let last = match List.rev path with x :: _ -> x | [] -> "" in
  let base, hash =
    match String.split_on_char '$' last with
    | owner :: method_name :: h :: _ -> (owner ^ "$" ^ method_name, Some h)
    | _ -> (last, None)
  in
  let sync_hashes =
    List.map
      (fun m -> String.sub (Digest.to_hex (Digest.string m)) 0 8)
      ("sync"
      :: List.map
           (fun m -> "sync/src/" ^ m ^ ".va")
           [
             "atomics";
             "channel";
             "condvar";
             "frozen";
             "handle";
             "mutex";
             "once";
             "rwlock";
             "semaphore";
             "waitgroup";
           ])
  in
  if
    (match hash with Some h -> List.mem h sync_hashes | None -> false)
    || List.mem "sync" (Mir.normalize_stdlib_path path)
  then Some base
  else None

(* Handle operations that only use the handle borrow it instead of
   consuming it: signalling a cancel source, cloning or viewing an
   owned backdrop, reading, writing, seeking, sizing, adapting a
   file to a stream, reading its descriptor, and reading or
   signalling a child pid. Close and wait are the consuming
   operations. The callee path head is the defining module identity
   and the argument type resolves to the same package, so a user
   function or type that shares a name does not borrow. *)
let borrows_handle path last arg_index arg_ty =
  let callee_in package =
    match path with
    | [ _ ] ->
        (* No defining-module identity reached MIR (fallback callee
           name only): the argument type package and method name
           decide, as before identity recognition. Borrowing only
           keeps the obligation live, so this cannot discharge it. *)
        true
    | identity :: _ -> Mir.identity_in_package package identity
    | [] -> false
  in
  callee_in "backdrop"
  && ((last = "cancel" || last = "CancelSource$cancel")
      && Mir.is_package_ty "backdrop" "CancelSource" arg_ty
     || List.mem last
          [
            "clone"; "OwnedBackdrop$clone"; "backdrop"; "OwnedBackdrop$backdrop";
          ]
        && Mir.is_package_ty "backdrop" "OwnedBackdrop" arg_ty)
  || callee_in "fs"
     && Mir.is_package_ty "fs" "File" arg_ty
     && ((arg_index = 1 && List.mem last [ "read"; "write"; "seek" ])
        || arg_index = 0
           && List.mem last
                [
                  "size";
                  "file_fd";
                  "file_reader";
                  "file_writer";
                  "fd";
                  "reader";
                  "writer";
                  "File$size";
                  "File$fd";
                  "File$reader";
                  "File$writer";
                ])
  || callee_in "fs"
     && Mir.is_package_ty "fs" "FileReader" arg_ty
     && arg_index = 0
     && List.mem last
          [
            "FileReader$read";
            "FileReader$read_exact";
            "FileReader$seek";
            "FileReader$size";
            "FileReader$fd";
          ]
  || callee_in "fs"
     && Mir.is_package_ty "fs" "FileWriter" arg_ty
     && arg_index = 0
     && List.mem last
          [
            "FileWriter$write";
            "FileWriter$write_all";
            "FileWriter$flush";
            "FileWriter$seek";
            "FileWriter$size";
            "FileWriter$fd";
          ]
  || callee_in "process"
     && Mir.is_package_ty "process" "Child" arg_ty
     && arg_index = 0
     && List.mem last
          [
            "child_pid"; "pid"; "child_kill"; "kill"; "Child$pid"; "Child$kill";
          ]

let callee_name (callee : Mir.value) instrs =
  (* Fn_ref result values are defined by an earlier instr in the fn;
     caller passes a vid -> path map built once per fn. *)
  ignore instrs;
  callee.Mir.vname

type ctx = {
  fn_refs : (int * string list) list;
  decls : Mir.type_decl list;
  mc : Hir.must_consume_decl list;
  module_name : string;
  collect : bool;
  mutable diags : Diagnostic.t list;
  (* Interprocedural summary: fn name -> parameter indices written
     through as must-consume out-parameters (D-CTL-9). *)
  out_params : (string * int list) list;
  borrow_receiver : bool;
  (* Inside a channel instantiation, loading the queued value out
     of its slot is the move the channel exists to make; the
     storage rejection applies to user storage, not the queue. *)
  channel_internal : bool;
  (* Value ids derived from this function's parameters, so a store
     through an out-parameter address is a tracked transfer to the
     caller's slot rather than untracked pointer storage. *)
  param_values : int list;
}

let must_consume ctx ty =
  Flow_check_mc.must_consume_in ctx.mc ctx.decls ctx.module_name ty

let finish_hint ctx ty =
  match Flow_check_mc.finisher_sigs_of ctx.mc ctx.decls ctx.module_name ty with
  | Some sigs ->
      "using one of: "
      ^ String.concat "; " (List.map (fun sg -> "`" ^ sg ^ "`") sigs)
  | None -> "exactly once"

let report ctx d =
  if
    ctx.collect
    && not
         (List.exists
            (fun (e : Va_base.Diagnostic.t) ->
              e.code = d.Va_base.Diagnostic.code
              && e.message = d.message
              && e.span.start_off = d.span.start_off)
            ctx.diags)
  then ctx.diags <- d :: ctx.diags

(* Allocator owner methods borrow or finish through a pointer
   receiver, so they are recognized by callee identity and receiver
   address origin rather than by a must-consume argument. The
   callee path is normalized to the defining package, and the
   receiver pointee must be that package's owner type, so a user
   type or function sharing a name does not borrow or finish. *)
type owner_method = {
  om_package : string;
  om_owner : string;
  om_method : string;
  om_inline : bool;
}

let owner_methods =
  [
    ( "heap",
      "Fixed",
      true,
      [ "allocator"; "used"; "remaining"; "owns"; "reset"; "deinit" ] );
    ( "heap",
      "Arena",
      true,
      [ "allocator"; "reserved"; "reset"; "reset_free"; "deinit" ] );
    ( "heap",
      "Gpa",
      false,
      [ "allocator"; "thread_safe_allocator"; "stats"; "deinit" ] );
    ( "heap",
      "DebugAllocator",
      true,
      [
        "allocator";
        "violations";
        "last_violation";
        "live_count";
        "live_bytes";
        "deinit";
      ] );
    ( "testing",
      "FailingAllocator",
      true,
      [ "allocator"; "allocations"; "failures"; "set_fail_after"; "deinit" ] );
  ]

let owner_method_of path args =
  match (path, args) with
  | [ package; last ], receiver :: _ -> (
      match String.split_on_char '$' last with
      | [ owner; method_name ] -> (
          match
            List.find_opt
              (fun (pkg, name, _, _) -> pkg = package && name = owner)
              owner_methods
          with
          | Some (_, _, inline, methods)
            when List.mem method_name methods
                 &&
                 match receiver.Mir.vty with
                 | Hir.Ty_pointer pointee ->
                     Mir.is_package_ty package owner pointee
                 | _ -> false ->
              Some
                {
                  om_package = package;
                  om_owner = owner;
                  om_method = method_name;
                  om_inline = inline;
                }
          | _ -> None)
      | _ -> None)
  | _ -> None

let pin_diag span name ty =
  diag "E0519" span
    (Printf.sprintf
       "`%s` cannot move here because an allocator view taken from it points \
        at this binding, so moving this %s would strand the view on the old \
        slot while the moved owner carries a second copy of its state. Finish \
        the owner here with `unsafe { %s.deinit() }` after the view's last \
        use, or move the owner before taking the view"
       name (ty_name ty) name)

(* Storage that cannot preserve the obligation to finish a resource
   handle exactly once is rejected wherever it appears, including
   inside [unsafe]: the boundary is storage and retention, not
   transient fallible return and immediate extraction. *)
let storage_diag span form ty =
  diag "E0518" span
    (Printf.sprintf
       "a `%s` cannot be kept in %s yet: that storage cannot preserve the \
        obligation to finish the handle exactly once, so it could be forgotten \
        there or copied out and finished twice. Keep the handle in its own \
        named binding and finish it explicitly, extracting a fallible result \
        immediately with `?` or `switch`"
       (ty_name ty) form)

let check_value_use ctx st v span =
  match value_oblig st v with
  | Consumed when must_consume ctx v.Mir.vty ->
      report ctx
        (diag "E0502" span
           (Printf.sprintf
              "`%s` was already finished with, so this %s cannot be used again"
              v.Mir.vname (ty_name v.Mir.vty)))
  | Maybe_live o when must_consume ctx v.Mir.vty ->
      report ctx
        (diag "E0502" span
           (Printf.sprintf
              "`%s` may already have been finished with on another path, so \
               this %s cannot be used here"
              o.oname (ty_name o.oty)))
  | Live _ | No_oblig | Consumed | Maybe_live _ -> ()

(* Extracting a sibling field from a partially taken container is
   the legal continuation of the first extraction, even though the
   container value itself was consumed by that extraction. A
   repeated field is rejected by the taken check in [Extract]. *)
let check_extract_use ctx st v span =
  match List.assoc_opt v.Mir.vid st.origins with
  | Some sid when List.exists (fun (s, _) -> s = sid) st.taken -> ()
  | _ -> check_value_use ctx st v span

let consume_value ?(allow_taken = false) ?(allow_pinned = false) ctx st v span =
  check_value_use ctx st v span;
  (match List.assoc_opt v.Mir.vid st.origins with
  | Some sid
    when must_consume ctx v.Mir.vty && (not allow_taken)
         && List.exists (fun (s, _) -> s = sid) st.taken
         && not
              (is_bare_hardcoded v.Mir.vty
              || Flow_check_mc.is_bare_annotated ctx.mc ctx.decls
                   ctx.module_name v.Mir.vty) ->
      report ctx
        (diag "E0502" span
           "this value contains a handle that was already taken out of it, so \
            the whole value cannot be copied or moved now: that would \
            duplicate the taken handle. Finish the remaining handles where \
            they are")
  | _ -> ());
  (match List.assoc_opt v.Mir.vid st.origins with
  | Some sid
    when (not allow_pinned) && (slot_state st sid).pinned
         && Mir.contains_allocator_owner_ty_in ctx.decls v.Mir.vty ->
      report ctx (pin_diag span v.Mir.vname v.Mir.vty)
  | _ -> ());
  (match List.assoc_opt v.Mir.vid st.origins with
  | Some sid when (slot_state st sid).deferred && must_consume ctx v.Mir.vty ->
      report ctx
        (diag "E0502" span
           (Printf.sprintf
              "`%s` is already scheduled to be finished by a `defer`, so it \
               cannot also be finished or moved here"
              v.Mir.vname))
  | _ -> ());
  match value_oblig st v with
  | (Live o | Maybe_live o) as oblig -> (
      ignore (oblig, o);
      let st = set_value st v Consumed in
      (* Consuming a loaded container moves the obligation out of its
         origin slot; extracting one payload does the same. *)
      match List.assoc_opt v.Mir.vid st.origins with
      | Some sid ->
          let ss = slot_state st sid in
          set_slot st sid { ss with oblig = Consumed }
      | None -> st)
  | No_oblig | Consumed -> st

(* Proving the plain member of a union, error union, or optional is
   present proves no handle is inside on this path. The obligation
   is discharged, not consumed: later loads of the same binding on
   this narrowed path stay legal, and no finish is owed at exit. *)
let discharge_value st v =
  let finished =
    match value_oblig st v with
    | Live o | Maybe_live o -> o.ospan :: st.finished
    | No_oblig | Consumed -> st.finished
  in
  let st = { st with finished } in
  let st = set_value st v No_oblig in
  match List.assoc_opt v.Mir.vid st.origins with
  | Some sid ->
      let ss = slot_state st sid in
      set_slot st sid { ss with oblig = No_oblig }
  | None -> st

let discharge_value_id st vid =
  let finished =
    match List.assoc_opt vid st.values with
    | Some (Live o) | Some (Maybe_live o) -> o.ospan :: st.finished
    | _ -> st.finished
  in
  let st =
    {
      st with
      finished;
      values = (vid, No_oblig) :: List.remove_assoc vid st.values;
    }
  in
  match List.assoc_opt vid st.origins with
  | Some sid ->
      let ss = slot_state st sid in
      set_slot st sid { ss with oblig = No_oblig }
  | None -> st

let operands_of = Flow_check_operands.operands_of

let transfer_instr ctx st0 (instr : Mir.instr) =
  let span = instr.Mir.ispan in
  let st = st0 in
  let st =
    match instr.Mir.idesc with
    | Mir.Alloca slot ->
        {
          st with
          slot_depths =
            (slot.Mir.sid, st.scope_depth)
            :: List.remove_assoc slot.Mir.sid st.slot_depths;
        }
    | Mir.Addr_of slot ->
        let ss = slot_state st slot.Mir.sid in
        (match ss.oblig with
        | Consumed
          when (Mir.contains_allocator_owner_ty_in ctx.decls slot.Mir.sty
               || Flow_check_mc.is_bare_annotated ctx.mc ctx.decls
                    ctx.module_name slot.Mir.sty)
               && (not ss.deferred)
               && not (List.exists (fun (s, _) -> s = slot.Mir.sid) st.taken) ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "`%s` was already moved or finished, so this %s cannot be \
                     used again"
                    slot.Mir.sname (ty_name slot.Mir.sty)))
        | _
          when ss.deferred
               && Mir.contains_allocator_owner_ty_in ctx.decls slot.Mir.sty ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "`%s` is already scheduled to be finished by a `defer`, so \
                     it cannot also be used or moved here"
                    slot.Mir.sname))
        | Live _ | Maybe_live _ | No_oblig | Consumed -> ());
        st
    | Mir.Load slot ->
        let ss = slot_state st slot.Mir.sid in
        if ss.init <> Init then
          report ctx
            (diag "E0500" span
               (Printf.sprintf
                  "`%s` might be read before it is set. Give it a starting \
                   value first"
                  slot.Mir.sname));
        (match ss.oblig with
        | Consumed
          when (must_consume ctx slot.Mir.sty
               || match slot.Mir.sty with Hir.Ty_fn _ -> true | _ -> false)
               && (not ss.deferred)
               (* A container with some fields taken out may be loaded
                  again to take a sibling field; extraction rejects a
                  repeated field and whole-value copy rejects any
                  taken field, so this cannot duplicate a handle. *)
               && not (List.exists (fun (s, _) -> s = slot.Mir.sid) st.taken) ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "`%s` was already finished with, so this %s cannot be used \
                     again"
                    slot.Mir.sname (ty_name slot.Mir.sty)))
        | Maybe_live o when must_consume ctx slot.Mir.sty && not ss.deferred ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "`%s` may already have been finished with on another path, \
                     so this %s cannot be used here"
                    o.oname (ty_name o.oty)))
        | Live _ | No_oblig | Consumed | Maybe_live _ -> ());
        (* Load of a bare must-consume slot moves the obligation out.
           Container slots keep it until a payload is extracted. *)
        if
          (is_bare_hardcoded slot.Mir.sty
          || Flow_check_mc.is_bare_annotated ctx.mc ctx.decls ctx.module_name
               slot.Mir.sty
          ||
          match (slot.Mir.sty, ss.oblig) with
          | Hir.Ty_fn _, (Live _ | Maybe_live _) -> true
          | _ -> false)
          && (not ss.deferred)
          && match ss.oblig with Live _ | Maybe_live _ -> true | _ -> false
        then set_slot st slot.Mir.sid { ss with oblig = Consumed }
        else st
    | Mir.Store (slot, v) ->
        if
          (match slot.Mir.sty with
            | Hir.Ty_optional _ | Hir.Ty_error_union _ -> true
            | _ -> false)
          && Flow_check_mc.resource_like_in ctx.mc ctx.decls ctx.module_name
               slot.Mir.sty
        then
          report ctx
            (storage_diag span
               (match slot.Mir.sty with
               | Hir.Ty_optional _ -> "a retained optional binding"
               | _ -> "a retained error-union binding")
               slot.Mir.sty);
        let ss = slot_state st slot.Mir.sid in
        (match List.assoc_opt slot.Mir.sid st.slot_depths with
        | Some d
          when d < st.scope_depth
               && must_consume ctx slot.Mir.sty
               &&
               match slot.Mir.sty with
               | Hir.Ty_join_handle _ -> true
               | _ -> false ->
            report ctx
              (diag "E0501" span
                 "a thread handle created inside `thread.scope` cannot be \
                  stored in a variable declared outside the scope, because the \
                  scope joins it when the scope ends. Join it inside the \
                  scope, or spawn it outside the scope")
        | _ -> ());
        (match ss.oblig with
        | Live o | Maybe_live o ->
            report ctx
              (diag "E0501" span
                 (Printf.sprintf
                    "`%s` is overwritten before being finished with. Finish \
                     this %s first, %s"
                    o.oname (ty_name o.oty) (finish_hint ctx o.oty)))
        | No_oblig | Consumed -> ());
        let is_errdefer_snapshot =
          String.ends_with ~suffix:".errdefer" slot.Mir.sname
        in
        let errdefer_owner =
          is_errdefer_snapshot
          && Mir.contains_allocator_owner_ty_in ctx.decls slot.Mir.sty
        in
        if errdefer_owner then
          report ctx
            (diag "E0501" span
               (Printf.sprintf
                  "`errdefer` cannot finish this %s yet: it snapshots the \
                   owner now, and allocations made through a view after this \
                   point would leave the snapshot stale, so the error path \
                   would deinit the wrong state. Use `defer unsafe { \
                   owner.deinit() }` when the owner is finished on every path, \
                   or deinit explicitly on the error path"
                  (ty_name slot.Mir.sty)));
        let oblig =
          if errdefer_owner then No_oblig
          else
            match value_oblig st v with
            | Live o -> Live { o with oname = slot.Mir.sname }
            | Maybe_live o -> Maybe_live { o with oname = slot.Mir.sname }
            | No_oblig | Consumed ->
                if
                  must_consume ctx slot.Mir.sty
                  (* A zero owner is not an owner: storing the zero
                     value into a slot that only contains allocator
                     owners creates no obligation. *)
                  && (not
                        (List.mem v.Mir.vid st.zero_values
                        && Mir.contains_allocator_owner_ty_in ctx.decls
                             slot.Mir.sty
                        && not
                             (Mir.contains_non_owner_must_consume_ty_in
                                ctx.decls slot.Mir.sty)))
                  && not
                       (ctx.borrow_receiver
                       && (slot.Mir.sname = "self" || slot.Mir.sname = "cond"))
                then
                  Live
                    {
                      ospan = span;
                      oname = slot.Mir.sname;
                      oty = slot.Mir.sty;
                      odepth = st.scope_depth;
                    }
                else No_oblig
        in
        let is_defer_snapshot =
          is_errdefer_snapshot
          || String.ends_with ~suffix:".defer" slot.Mir.sname
          || String.contains slot.Mir.sname '.'
             && List.mem "defer" (String.split_on_char '.' slot.Mir.sname)
        in
        let origin_oblig = value_oblig st v in
        let st = consume_value ~allow_pinned:is_defer_snapshot ctx st v span in
        let st =
          if errdefer_owner then
            (* The rejected errdefer snapshot discharges nothing:
               put the obligation back on the origin binding so the
               success path is checked normally and the rejection
               does not cascade. *)
            match List.assoc_opt v.Mir.vid st.origins with
            | Some sid ->
                let orig = slot_state st sid in
                set_slot st sid
                  {
                    orig with
                    oblig =
                      (match origin_oblig with
                      | (Live _ | Maybe_live _) as o -> o
                      | No_oblig | Consumed -> orig.oblig);
                    deferred = false;
                  }
            | None -> st
          else if is_defer_snapshot then
            match List.assoc_opt v.Mir.vid st.origins with
            | Some sid ->
                let orig = slot_state st sid in
                set_slot st sid { orig with oblig = Consumed; deferred = true }
            | None -> st
          else st
        in
        let st =
          match oblig with
          | Live o | Maybe_live o -> { st with covered = o.ospan :: st.covered }
          | No_oblig | Consumed -> st
        in
        (* A fresh value in the slot starts with no fields taken;
           loop-carried outcome slots extract the same payload name
           on every iteration. *)
        let st =
          {
            st with
            taken = List.filter (fun (sid, _) -> sid <> slot.Mir.sid) st.taken;
          }
        in
        set_slot st slot.Mir.sid
          { init = Init; oblig; deferred = ss.deferred; pinned = false }
    | Mir.Call (callee, args, _) ->
        let path =
          Mir.normalize_stdlib_path
            (Option.value
               (List.assoc_opt callee.Mir.vid ctx.fn_refs)
               ~default:[ callee_name callee [] ])
        in
        let last = match List.rev path with x :: _ -> x | [] -> "" in
        let outs =
          match List.assoc_opt last ctx.out_params with
          | Some idxs -> idxs
          | None -> (
              match List.assoc_opt (String.concat "." path) ctx.out_params with
              | Some idxs -> idxs
              | None -> [])
        in
        (* Allocator owner borrow, pin, and finish through the
           pointer receiver. [allocator()] on an inline owner pins
           its slot; [deinit()] finishes the obligation and clears
           the pin; reset and the query methods borrow. A receiver
           that is not a local slot (a [*Owner] parameter) transfers
           nothing here: the caller binding keeps its obligation. *)
        let st =
          match (owner_method_of path args, args) with
          | Some om, receiver :: _ -> (
              match List.assoc_opt receiver.Mir.vid st.addr_slots with
              | None -> st
              | Some sid ->
                  let ss = slot_state st sid in
                  if
                    (om.om_method = "reset" || om.om_method = "reset_free")
                    && ss.deferred
                    &&
                    match ss.oblig with
                    | Live _ | Maybe_live _ -> true
                    | No_oblig | Consumed -> false
                  then (
                    report ctx
                      (diag "E0502" span
                         (Printf.sprintf
                            "a deferred `%s` does not reset the owner that \
                             allocator views point at, because `defer` \
                             snapshots the owner value. Reset the owner \
                             directly where the views are dead, or defer \
                             `deinit()` instead"
                            om.om_method));
                    (* Discharge the snapshot so the rejection does
                       not cascade into a forgotten-owner report. *)
                    set_slot st sid { ss with oblig = Consumed })
                  else if om.om_method = "deinit" then
                    let finished =
                      match ss.oblig with
                      | Live o | Maybe_live o -> o.ospan :: st.finished
                      | No_oblig | Consumed -> st.finished
                    in
                    set_slot { st with finished } sid
                      { ss with oblig = Consumed; pinned = false }
                  else if om.om_method = "allocator" && om.om_inline then
                    set_slot st sid { ss with pinned = true }
                  else st)
          | _ -> st
        in
        (* A listed finisher through a pointer receiver discharges
           the obligation in the receiver slot, like an allocator
           owner [deinit]. *)
        let st =
          List.fold_left
            (fun acc (arg_index, arg) ->
              if
                Flow_check_mc.classify_call ctx.mc ctx.decls ctx.module_name
                  path args arg_index arg.Mir.vty
                <> Flow_check_mc.Finish
              then acc
              else
                match
                  (arg.Mir.vty, List.assoc_opt arg.Mir.vid acc.addr_slots)
                with
                | Hir.Ty_pointer _, Some sid ->
                    let ss = slot_state acc sid in
                    if ss.deferred then
                      report ctx
                        (diag "E0502" span
                           (Printf.sprintf
                              "`%s` is already scheduled to be finished by \
                               a                                `defer`, so it \
                               cannot also be finished or \
                               moved                                here"
                              arg.Mir.vname));
                    let finished =
                      match ss.oblig with
                      | Live o | Maybe_live o -> o.ospan :: acc.finished
                      | No_oblig | Consumed -> acc.finished
                    in
                    set_slot { acc with finished } sid
                      { ss with oblig = Consumed; pinned = false }
                | _ -> acc)
            st
            (List.mapi (fun i arg -> (i, arg)) args)
        in
        (* Every must-consume argument is consumed by the call:
           join/detach/close consume by design (D-CON-2/D-CON-15);
           passing to any other callee is a move/transfer. *)
        let st =
          match value_oblig st callee with
          | Live _ | Maybe_live _ -> consume_value ctx st callee span
          | No_oblig | Consumed -> st
        in
        let st =
          List.fold_left
            (fun acc (arg_index, arg) ->
              (* A closure that captured a handle owns finishing it;
                 passing it to another function would let that function
                 call it zero or many times, so it must be called
                 directly here instead. *)
              (match (arg.Mir.vty, value_oblig acc arg) with
              | Hir.Ty_fn _, (Live _ | Maybe_live _)
                when not (last = "spawn" && List.mem "thread" path) ->
                  report ctx
                    (diag "E0501" span
                       "this closure captured a handle that must \
                        be                         finished exactly once, so \
                        it cannot be passed to                         another \
                        function. Call it directly here, or \
                        pass                         the handle itself instead")
              | _ -> ());
              (* cancel() only signals; close() is what finishes a
                 CancelSource, so cancel does not consume it.
                 Likewise OwnedBackdrop.clone() and .backdrop()
                 borrow the handle: the receiver stays live and its
                 close() is still owed, while the clone result is a
                 fresh must-consume value. *)
              if
                Flow_check_mc.classify_call ctx.mc ctx.decls ctx.module_name
                  path args arg_index arg.Mir.vty
                = Flow_check_mc.Borrow
                || borrows_handle path last arg_index arg.Mir.vty
                ||
                match sync_method_base path with
                | Some base
                  when (not
                          (String.ends_with ~suffix:"$deinit" base
                          || base = "deinit"
                          || String.ends_with ~suffix:"$close" base
                          || base = "close"))
                       && Mir.is_sync_handle_ty arg.Mir.vty
                       && (arg_index = 0
                          || String.ends_with ~suffix:"$wait_until" base
                             && arg_index = 2) ->
                    true
                | _ -> false
              then
                (* A borrowing use of a handle extracted from an
                   aggregate puts it back: untake its field so a
                   later borrow or finish can extract it again. *)
                let acc =
                  match List.assoc_opt arg.Mir.vid acc.extracted with
                  | Some (sid, field) -> (
                      let ss = slot_state acc sid in
                      let acc =
                        {
                          acc with
                          taken =
                            List.filter (fun t -> t <> (sid, field)) acc.taken;
                        }
                      in
                      match (ss.oblig, value_oblig acc arg) with
                      | Consumed, (Live _ | Maybe_live _) ->
                          set_slot acc sid
                            {
                              ss with
                              oblig =
                                Live
                                  {
                                    ospan = span;
                                    oname = arg.Mir.vname;
                                    oty = arg.Mir.vty;
                                    odepth = acc.scope_depth;
                                  };
                            }
                      | _ -> acc)
                  | None -> acc
                in
                (* The load moved the obligation out of its slot;
                   cancel only signals, so put it back. *)
                match List.assoc_opt arg.Mir.vid acc.origins with
                | Some sid -> (
                    let ss = slot_state acc sid in
                    match value_oblig acc arg with
                    | Live _ | Maybe_live _ ->
                        if ss.deferred then acc
                        else
                          set_slot acc sid
                            {
                              ss with
                              oblig =
                                Live
                                  {
                                    ospan = span;
                                    oname = arg.Mir.vname;
                                    oty = arg.Mir.vty;
                                    odepth = acc.scope_depth;
                                  };
                            }
                    | No_oblig | Consumed -> acc)
                | None -> acc
              else
                let acc =
                  let is_finish =
                    Flow_check_mc.classify_call ctx.mc ctx.decls ctx.module_name
                      path args arg_index arg.Mir.vty
                    = Flow_check_mc.Finish
                    || List.mem last
                         [
                           "join";
                           "detach";
                           "close";
                           "deinit";
                           "file_close";
                           "File$close";
                           "FileReader$close";
                           "FileWriter$close";
                           "wait";
                         ]
                    ||
                    match sync_method_base path with
                    | Some base ->
                        String.ends_with ~suffix:"$deinit" base
                        || String.ends_with ~suffix:"$close" base
                    | None -> false
                  in
                  match value_oblig acc arg with
                  | Live o | Maybe_live o ->
                      if is_finish then
                        { acc with finished = o.ospan :: acc.finished }
                      else { acc with covered = o.ospan :: acc.covered }
                  | No_oblig | Consumed -> acc
                in
                consume_value ctx acc arg span)
            st
            (List.mapi (fun i arg -> (i, arg)) args)
        in
        (* Out-parameter transfer: callee writes a fresh must-consume
           value through &slot; the caller slot becomes Live, and a
           previously Live slot overwritten this way leaks. *)
        let st =
          List.fold_left
            (fun acc (i, arg) ->
              if not (List.mem i outs) then acc
              else
                match List.assoc_opt arg.Mir.vid acc.addr_slots with
                | None ->
                    (* Writing a resource handle through an address that
                       is not a local slot (or this function's own
                       out-parameter) is pointer storage: no tracked
                       obligation is created for the caller. *)
                    let pointee =
                      match arg.Mir.vty with
                      | Hir.Ty_pointer inner -> inner
                      | ty -> ty
                    in
                    if
                      Flow_check_mc.resource_like_in ctx.mc ctx.decls
                        ctx.module_name pointee
                      && not (List.mem arg.Mir.vid ctx.param_values)
                    then
                      report ctx
                        (storage_diag span "heap slice or pointer storage"
                           pointee);
                    acc
                | Some sid ->
                    let ss = slot_state acc sid in
                    (match ss.oblig with
                    | Live o | Maybe_live o ->
                        report ctx
                          (diag "E0501" span
                             (Printf.sprintf
                                "`%s` is overwritten before being finished \
                                 with. Finish this %s first, %s"
                                o.oname (ty_name o.oty) (finish_hint ctx o.oty)))
                    | No_oblig | Consumed -> ());
                    let pointee =
                      match arg.Mir.vty with
                      | Hir.Ty_pointer inner -> inner
                      | ty -> ty
                    in
                    set_slot acc sid
                      {
                        init = Init;
                        deferred = ss.deferred;
                        pinned = false;
                        oblig =
                          Live
                            {
                              ospan = span;
                              oname = arg.Mir.vname;
                              oty = pointee;
                              odepth = acc.scope_depth;
                            };
                      })
            st
            (List.mapi (fun i arg -> (i, arg)) args)
        in
        let joined = String.concat "." path in
        if joined = "thread.scope_enter" then
          { st with scope_depth = st.scope_depth + 1 }
        else if joined = "thread.scope_exit" then
          (* The scope joins every child spawned inside it, so live
             JoinHandle obligations from this depth are finished. *)
          let finish oblig =
            match oblig with
            | (Live o | Maybe_live o)
              when o.odepth = st.scope_depth
                   &&
                   match o.oty with
                   | Hir.Ty_join_handle _ -> true
                   | _ -> false ->
                Consumed
            | _ -> oblig
          in
          {
            st with
            scope_depth = max 0 (st.scope_depth - 1);
            slots =
              List.map
                (fun (sid, ss) -> (sid, { ss with oblig = finish ss.oblig }))
                st.slots;
            values = List.map (fun (vid, o) -> (vid, finish o)) st.values;
          }
        else st
    | Mir.Store_ptr (addr, v) ->
        let st =
          (* Replacing a field that still holds a live handle would
             drop the old obligation. Replacing a field already taken
             out and finished starts a fresh obligation. *)
          match List.assoc_opt addr.Mir.vid st.addr_fields with
          | Some (sid, field) when must_consume ctx v.Mir.vty ->
              let ss = slot_state st sid in
              if List.mem (sid, field) st.taken then
                set_slot
                  {
                    st with
                    taken = List.filter (fun t -> t <> (sid, field)) st.taken;
                  }
                  sid
                  {
                    ss with
                    oblig =
                      Live
                        {
                          ospan = span;
                          oname = addr.Mir.vname;
                          oty = v.Mir.vty;
                          odepth = st.scope_depth;
                        };
                  }
              else (
                (match ss.oblig with
                | Live _ | Maybe_live _ ->
                    report ctx
                      (diag "E0501" span
                         (Printf.sprintf
                            "field `%s` is overwritten before the %s it \
                             holds                              is finished \
                             with. Finish the old value first, \
                             or                              transfer it out \
                             before replacing it"
                            field (ty_name v.Mir.vty)))
                | No_oblig | Consumed -> ());
                st)
          | _ -> st
        in
        if List.mem addr.Mir.vid st.global_addrs && must_consume ctx v.Mir.vty
        then
          report ctx
            (diag "E0501" span
               (Printf.sprintf
                  "a handle stored in a mutable global can be forgotten and \
                   never finished. Keep it in a local binding and finish it %s"
                  (finish_hint ctx v.Mir.vty)))
        else if
          (Flow_check_mc.resource_like_in ctx.mc ctx.decls ctx.module_name
             v.Mir.vty
          || Mir.contains_allocator_owner_ty_in ctx.decls v.Mir.vty)
          && (not (List.mem_assoc addr.Mir.vid st.addr_slots))
          && not (List.mem addr.Mir.vid ctx.param_values)
        then
          report ctx
            (storage_diag span "heap slice or pointer storage" v.Mir.vty);
        consume_value ctx st v span
    | Mir.Aggregate (_, vs) ->
        (match instr.Mir.iresult with
        | Some result
          when Flow_check_mc.contains_retained_form_in ctx.mc ctx.decls
                 ctx.module_name result.Mir.vty ->
            report ctx
              (storage_diag span
                 "a struct, tuple, or enum payload as an optional or error \
                  union"
                 result.Mir.vty)
        | Some _ | None -> ());
        List.iter
          (fun v ->
            match (v.Mir.vty, value_oblig st v) with
            | Hir.Ty_fn _, (Live _ | Maybe_live _) ->
                report ctx
                  (diag "E0501" span
                     "this closure captured a handle that must be finished \
                      exactly once, so it cannot be stored in a container. \
                      Call it directly here instead")
            | _ -> ())
          vs;
        List.fold_left (fun acc v -> consume_value ctx acc v span) st vs
    | Mir.Make_error_union (v, _) | Mir.Make_optional (Some v) ->
        consume_value ctx st v span
    | Mir.Extract (v, field) -> (
        (* Extracting a variant payload discharges the enum or
           union obligation itself: the matched variant is the one
           present on this path, so a plain payload proves no
           handle is inside, and a handle payload carries its own
           fresh obligation as the result. Containers are
           different: siblings stay available below. *)
        let is_enum_or_union =
          match v.Mir.vty with
          | Hir.Ty_union _ -> true
          | Hir.Ty_named path ->
              List.exists
                (function
                  | Mir.Decl_enum (n, _, _, _) -> (
                      n = Mir.decl_key path
                      ||
                      (* Package entry path ([process; WaitOutcome])
                         for a declaration keyed by its defining
                         module. *)
                      match (String.split_on_char '\x00' n, List.rev path) with
                      | [ _; decl_name ], last :: _ -> decl_name = last
                      | _ -> false)
                  | _ -> false)
                ctx.decls
          | _ -> false
        in
        if is_enum_or_union && must_consume ctx v.Mir.vty then
          match instr.Mir.iresult with
          | Some result when must_consume ctx result.Mir.vty ->
              consume_value ctx st v span
          | Some _ | None -> discharge_value st v
        else
          (* Taking a must-consume element out of a container records
           that element as taken; sibling elements stay available, so
           [pair.0] then [pair.1] works and a second [pair.0] fails. *)
          match instr.Mir.iresult with
          | Some result when must_consume ctx result.Mir.vty -> (
              check_extract_use ctx st v span;
              (match List.assoc_opt v.Mir.vid st.origins with
              | Some sid
                when (slot_state st sid).pinned
                     && Mir.contains_allocator_owner_ty_in ctx.decls
                          result.Mir.vty ->
                  report ctx (pin_diag span v.Mir.vname result.Mir.vty)
              | _ -> ());
              match List.assoc_opt v.Mir.vid st.origins with
              | Some sid ->
                  if List.mem (sid, field) st.taken then (
                    report ctx
                      (diag "E0502" span
                         "this handle was already taken out of its container, \
                          so it cannot be taken out again");
                    st)
                  else
                    let taken = (sid, field) :: st.taken in
                    let fields =
                      match v.Mir.vty with
                      | Hir.Ty_tuple elems ->
                          List.mapi
                            (fun i elem -> (string_of_int i, elem))
                            elems
                      | Hir.Ty_record rec_fields ->
                          List.map (fun (n, t, _) -> (n, t)) rec_fields
                      | Hir.Ty_named path -> (
                          match
                            List.find_map
                              (function
                                | Mir.Decl_struct (p, sfields, _, _)
                                  when p = String.concat "." path ->
                                    Some
                                      (List.map
                                         (fun (f : Hir.field) ->
                                           (f.Hir.fname, f.Hir.fty))
                                         sfields)
                                | _ -> None)
                              ctx.decls
                          with
                          | Some fields -> fields
                          | None -> [])
                      | _ -> []
                    in
                    let all_taken =
                      fields <> []
                      && List.for_all
                           (fun (name, ty) ->
                             (not (must_consume ctx ty))
                             || List.mem (sid, name) taken)
                           fields
                    in
                    if all_taken then
                      let finished =
                        match value_oblig st v with
                        | Live o | Maybe_live o -> o.ospan :: st.finished
                        | No_oblig | Consumed -> (
                            match (slot_state st sid).oblig with
                            | Live o | Maybe_live o -> o.ospan :: st.finished
                            | No_oblig | Consumed -> st.finished)
                      in
                      let ss = slot_state st sid in
                      set_slot
                        { st with taken; finished }
                        sid
                        { ss with oblig = Consumed }
                    else { st with taken }
              | None -> st)
          | Some _ | None -> (
              check_extract_use ctx st v span;
              (* Reading a plain field borrows the container: the load
               moved a bare handle obligation out of its slot, so put
               it back for the finish that is still owed. *)
              match (value_oblig st v, List.assoc_opt v.Mir.vid st.origins) with
              | (Live o | Maybe_live o), Some sid
                when must_consume ctx v.Mir.vty
                     && (is_bare_hardcoded v.Mir.vty
                        || Flow_check_mc.is_bare_annotated ctx.mc ctx.decls
                             ctx.module_name v.Mir.vty)
                     && (slot_state st sid).oblig = Consumed
                     && not (List.exists (fun (s, _) -> s = sid) st.taken) ->
                  let ss = slot_state st sid in
                  if ss.deferred then st
                  else
                    set_slot (set_value st v No_oblig) sid
                      { ss with oblig = Live o }
              | _ -> st))
    | Mir.Load_ptr v -> (
        (* Copying a handle out of slice, array, or pointer storage
           duplicates the obligation: the element stays in place and
           can be copied out and finished again. *)
        match instr.Mir.iresult with
        | Some result
          when must_consume ctx result.Mir.vty && not ctx.channel_internal ->
            report ctx
              (storage_diag span "a slice, array, or pointer element"
                 result.Mir.vty);
            consume_value ctx st v span
        | Some _ | None ->
            check_value_use ctx st v span;
            st)
    | Mir.Unwrap_error v | Mir.Unwrap_optional v -> (
        match instr.Mir.iresult with
        | Some result when must_consume ctx result.Mir.vty ->
            consume_value ~allow_taken:true ctx st v span
        | Some _ when must_consume ctx v.Mir.vty -> discharge_value st v
        | Some _ | None ->
            check_value_use ctx st v span;
            st)
    | Mir.Convert (v, _) -> (
        (* Converting a union to one member moves the obligation: the
           result carries it when the member must be consumed, and a
           conversion to a plain member proves the must-consume member
           is not present on this path. *)
        match instr.Mir.iresult with
        | Some result when must_consume ctx result.Mir.vty ->
            consume_value ~allow_taken:true ctx st v span
        | Some _ when must_consume ctx v.Mir.vty -> discharge_value st v
        | Some _ | None ->
            check_value_use ctx st v span;
            st)
    | Mir.Closure (_, captures) ->
        List.iter
          (fun v ->
            if
              Flow_check_mc.contains_retained_form_in ctx.mc ctx.decls
                ctx.module_name v.Mir.vty
            then
              report ctx
                (storage_diag span
                   "a closure capture as an optional or error union" v.Mir.vty))
          captures;
        List.fold_left (fun acc v -> consume_value ctx acc v span) st captures
    | _ ->
        List.iter
          (fun v -> check_value_use ctx st v span)
          (operands_of instr.Mir.idesc);
        st
  in
  match instr.Mir.iresult with
  | Some result
    when must_consume ctx result.Mir.vty
         ||
         match instr.Mir.idesc with
         | Mir.Load slot -> (
             match (slot_state st0 slot.Mir.sid).oblig with
             | Live _ | Maybe_live _ -> true
             | No_oblig | Consumed -> false)
         | Mir.Closure (_, captures) ->
             List.exists (fun v -> must_consume ctx v.Mir.vty) captures
         | _ -> false -> (
      let oblig =
        match instr.Mir.idesc with
        | Mir.Load slot -> (slot_state st0 slot.Mir.sid).oblig
        | Mir.Zero _ | Mir.Null
        | Mir.Make_optional None
        | Mir.Make_error_union (_, true) ->
            No_oblig
        | Mir.Convert (v, _)
        | Mir.Unwrap_error v
        | Mir.Unwrap_optional v
        | Mir.Make_optional (Some v)
        | Mir.Make_error_union (v, false)
          when List.mem v.Mir.vid st0.zero_values ->
            No_oblig
        | _ ->
            Live
              {
                ospan = span;
                oname = result.Mir.vname;
                oty = result.Mir.vty;
                odepth = st.scope_depth;
              }
      in
      (* Load already moved the obligation out of the slot above;
         recover it from the pre-transfer state via result origin. *)
      let oblig =
        match instr.Mir.idesc with
        | Mir.Load slot -> (
            match (slot_state st0 slot.Mir.sid).oblig with
            | Consumed
              when List.exists (fun (s, _) -> s = slot.Mir.sid) st.taken ->
                Live
                  {
                    ospan = span;
                    oname = slot.Mir.sname;
                    oty = slot.Mir.sty;
                    odepth = st.scope_depth;
                  }
            | oblig -> oblig)
        | _ -> oblig
      in
      let st = set_value st result oblig in
      let st =
        match instr.Mir.idesc with
        | Mir.Zero _ | Mir.Null
        | Mir.Make_optional None
        | Mir.Make_error_union (_, true) ->
            { st with zero_values = result.Mir.vid :: st.zero_values }
        | Mir.Convert (v, _)
        | Mir.Unwrap_error v
        | Mir.Unwrap_optional v
        | Mir.Make_optional (Some v)
        | Mir.Make_error_union (v, false)
          when List.mem v.Mir.vid st0.zero_values ->
            { st with zero_values = result.Mir.vid :: st.zero_values }
        | Mir.Load slot
          when (slot_state st0 slot.Mir.sid).oblig = No_oblig
               && Mir.contains_allocator_owner_ty_in ctx.decls slot.Mir.sty
               && not
                    (Mir.contains_non_owner_must_consume_ty_in ctx.decls
                       slot.Mir.sty) ->
            { st with zero_values = result.Mir.vid :: st.zero_values }
        | _ -> st
      in
      match instr.Mir.idesc with
      | Mir.Extract (v, field) -> (
          match List.assoc_opt v.Mir.vid st.origins with
          | Some sid ->
              {
                st with
                extracted =
                  (result.Mir.vid, (sid, field))
                  :: List.remove_assoc result.Mir.vid st.extracted;
              }
          | None -> st)
      | Mir.Convert (v, _)
      | Mir.Unwrap_error v
      | Mir.Unwrap_optional v
      | Mir.Make_error_union (v, false)
      | Mir.Make_optional (Some v) -> (
          match List.assoc_opt v.Mir.vid st.origins with
          | Some sid ->
              {
                st with
                origins =
                  (result.Mir.vid, sid)
                  :: List.remove_assoc result.Mir.vid st.origins;
              }
          | None -> st)
      | Mir.Load slot ->
          {
            st with
            origins =
              (result.Mir.vid, slot.Mir.sid)
              :: List.remove_assoc result.Mir.vid st.origins;
          }
      | Mir.Global_ref _ ->
          { st with global_addrs = result.Mir.vid :: st.global_addrs }
      | Mir.Addr_of slot ->
          {
            st with
            addr_slots =
              (result.Mir.vid, slot.Mir.sid)
              :: List.remove_assoc result.Mir.vid st.addr_slots;
          }
      | (Mir.Field_addr (base, _) | Mir.Index_addr (base, _)) as desc ->
          let field =
            match desc with Mir.Field_addr (_, f) -> f | _ -> "<index>"
          in
          let st =
            match List.assoc_opt base.Mir.vid st.addr_slots with
            | Some sid ->
                {
                  st with
                  addr_slots =
                    (result.Mir.vid, sid)
                    :: List.remove_assoc result.Mir.vid st.addr_slots;
                  addr_fields =
                    (result.Mir.vid, (sid, field))
                    :: List.remove_assoc result.Mir.vid st.addr_fields;
                }
            | None -> st
          in
          if List.mem base.Mir.vid st.global_addrs then
            { st with global_addrs = result.Mir.vid :: st.global_addrs }
          else st
      | _ -> st)
  | Some result -> (
      let st =
        match instr.Mir.idesc with
        | Mir.Zero _ | Mir.Null
        | Mir.Make_optional None
        | Mir.Make_error_union (_, true) ->
            { st with zero_values = result.Mir.vid :: st.zero_values }
        | _ -> st
      in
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
      | Mir.Addr_of slot ->
          {
            st with
            addr_slots =
              (result.Mir.vid, slot.Mir.sid)
              :: List.remove_assoc result.Mir.vid st.addr_slots;
          }
      | (Mir.Field_addr (base, _) | Mir.Index_addr (base, _)) as desc ->
          let field =
            match desc with Mir.Field_addr (_, f) -> f | _ -> "<index>"
          in
          let st =
            match List.assoc_opt base.Mir.vid st.addr_slots with
            | Some sid ->
                {
                  st with
                  addr_slots =
                    (result.Mir.vid, sid)
                    :: List.remove_assoc result.Mir.vid st.addr_slots;
                  addr_fields =
                    (result.Mir.vid, (sid, field))
                    :: List.remove_assoc result.Mir.vid st.addr_fields;
                }
            | None -> st
          in
          if List.mem base.Mir.vid st.global_addrs then
            { st with global_addrs = result.Mir.vid :: st.global_addrs }
          else st
      | _ -> st)
  | None -> st
