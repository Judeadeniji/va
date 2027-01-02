open Va_base
open Va_hir

(* [oid] identifies one obligation across its copies (loads, stores,
   extracts): finished/covered suppression keys on it, never on the
   span alone, because sibling obligations can share a span (two
   handles destructured from one pattern). *)
type obligation = {
  oid : string;
  ospan : Span.t;
  oname : string;
  oty : Hir.ty;
  odepth : int;
}

type oblig_state =
  | No_oblig
  | Live of obligation
  | Maybe_live of obligation
  | Consumed

type init_state = Init | Uninit | Maybe_init

(* Cleanup scheduled for a slot obligation. [Deferred] cleanup
   runs on every exit, so the obligation is discharged by the
   cleanup and cannot be moved, finished, or returned meanwhile.
   [Errdeferred] cleanup runs only on an error exit, so the
   obligation is still owed on the success path and may be
   returned to the caller, but moving or finishing it before an
   error exit would let the cleanup finish it a second time. *)
type defer_kind = Not_deferred | Deferred | Errdeferred | Cleanup_deferred

type slot_state = {
  init : init_state;
  oblig : oblig_state;
  deferred : defer_kind;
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
  (* Address of a field place: root slot, dot path from the root,
     and the root type, so a field finish or replacement can tell
     whether the root obligation is discharged. *)
  addr_fields : (int * (int * string * Hir.ty)) list;
  slot_depths : (int * int) list;
  scope_depth : int;
  (* Field places taken out of a root slot, by dot path. The flag
     marks a final take (moved, finished, or transferred) as
     opposed to a traversal extract on the way to a nested field:
     only a final take of an ancestor covers the leaves under it. *)
  taken : (int * string * bool) list;
  (* A value extracted from a field place: root slot, dot path,
     the root obligation as it was before the first extract in the
     chain (what a borrow of the place puts back), and root type. *)
  extracted : (int * (int * string * oblig_state * Hir.ty)) list;
  (* Must-consume fields taken out of a value that has no place: a
     tuple or record literal, or a call result, destructured where
     it stands. The value obligation is discharged once the taken
     fields cover every must-consume leaf, and sibling fields stay
     available meanwhile, exactly as for a named place. *)
  value_taken : (int * string list) list;
  finished : string list;
  covered : string list;
  (* Value ids known to be the zero value, so storing one into an
     allocator-owner slot creates no obligation: a zero owner is
     not an owner. *)
  zero_values : int list;
  (* Defer snapshot slot -> origin slot. Finishing the snapshot
     in cleanup discharges the origin obligation. *)
  defer_links : (int * int) list;
  (* Conditional transfers: an insertion that can fail hands the
     element back to the caller's binding on the failure edge and
     consumes it on the success edge. Keyed by the result value id;
     [c_result_slot] records where the result was stored so a load
     of that slot resolves the same transfer. *)
  conditionals : conditional list;
}

and conditional = {
  c_result : int;
  c_result_slot : int option;
  c_slot : int;
  c_oblig : obligation;
  c_bool : bool;
  c_span : Span.t;
  c_resolved : bool;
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
    value_taken = [];
    finished = [];
    covered = [];
    zero_values = [];
    defer_links = [];
    conditionals = [];
  }

let slot_state st sid =
  match List.assoc_opt sid st.slots with
  | Some s -> s
  | None ->
      {
        init = Uninit;
        oblig = No_oblig;
        deferred = Not_deferred;
        pinned = false;
      }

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
              deferred =
                (if sa.deferred = sb.deferred then sa.deferred else Not_deferred);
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
    value_taken =
      List.filter_map
        (fun (vid, paths) ->
          match List.assoc_opt vid b.value_taken with
          | Some other ->
              Some (vid, List.filter (fun path -> List.mem path other) paths)
          | None -> None)
        a.value_taken;
    finished = List.sort_uniq compare (a.finished @ b.finished);
    covered = List.sort_uniq compare (a.covered @ b.covered);
    zero_values =
      List.filter (fun vid -> List.mem vid b.zero_values) a.zero_values;
    defer_links =
      List.filter (fun pair -> List.mem pair b.defer_links) a.defer_links;
    conditionals = List.sort_uniq compare (a.conditionals @ b.conditionals);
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
  && List.sort compare a.taken = List.sort compare b.taken
  && List.sort compare a.extracted = List.sort compare b.extracted
  && List.sort compare a.value_taken = List.sort compare b.value_taken
  && List.sort compare a.slot_depths = List.sort compare b.slot_depths
  && a.scope_depth = b.scope_depth
  && List.sort compare a.zero_values = List.sort compare b.zero_values
  && List.sort compare a.defer_links = List.sort compare b.defer_links
  && List.sort compare a.conditionals = List.sort compare b.conditionals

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

(* Insertion operations whose failure hands the element back to
   the caller: [List.push], [Map.put], [List.set] (false when out
   of bounds), and Mutex/RwLock [init]/[set]/[replace] on an
   allocation or backdrop failure. The value argument index and
   whether success is a [true] result (rather than a non-error
   result) are fixed by the stdlib definition, identified by the
   defining module digest in the instantiation name. *)
let conditional_op_of_name name =
  let last =
    match List.rev (String.split_on_char '.' name) with
    | segment :: _ -> segment
    | [] -> name
  in
  let digest m = String.sub (Digest.to_hex (Digest.string m)) 0 8 in
  let collections_hashes =
    List.map digest [ "collections/src/list.va"; "collections/src/map.va" ]
  in
  let sync_hashes =
    List.map digest [ "sync/src/mutex.va"; "sync/src/rwlock.va" ]
  in
  match String.split_on_char '$' last with
  | owner :: method_name :: hash :: _ -> (
      match (owner, method_name) with
      | "List", "push" when List.mem hash collections_hashes -> Some (1, false)
      | "List", "set" when List.mem hash collections_hashes -> Some (2, true)
      | "Map", "put" when List.mem hash collections_hashes -> Some (2, false)
      | ("Mutex" | "RwLock"), "init" when List.mem hash sync_hashes ->
          Some (1, false)
      | ("Mutex" | "RwLock"), "init_page" when List.mem hash sync_hashes ->
          Some (0, false)
      | ("Mutex" | "RwLock"), ("set" | "replace") when List.mem hash sync_hashes
        ->
          Some (2, false)
      | _ -> None)
  | _ -> None

let conditional_op_of_path path =
  match List.rev path with
  | last :: _ -> conditional_op_of_name last
  | [] -> None

(* Resolve a conditional transfer on a branch edge: success
   consumes the element binding, failure restores it as live so
   the caller still owes exactly one finish. *)
let resolve_conditional st result_vid success =
  match List.find_opt (fun c -> c.c_result = result_vid) st.conditionals with
  | None -> st
  | Some c ->
      let ss = slot_state st c.c_slot in
      let oblig = if success then Consumed else Live c.c_oblig in
      {
        (set_slot st c.c_slot { ss with oblig }) with
        conditionals =
          List.map
            (fun x ->
              if x.c_oblig.oid = c.c_oblig.oid then { x with c_resolved = true }
              else x)
            st.conditionals;
      }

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
  (* Inside a container or sync payload instantiation, storing an
     element into its slot and loading it back out is the transfer
     the container exists to make; the storage rejection applies to
     user storage, not to the container's own slots, whose teardown
     finishes every live element exactly once. *)
  container_internal : bool;
  (* Value ids derived from this function's parameters, so a store
     through an out-parameter address is a tracked transfer to the
     caller's slot rather than untracked pointer storage. *)
  param_values : int list;
  (* Value ids loaded through a pointer only to be borrowed by the
     one call that uses them: a value-self method called on a [*T]
     receiver. The load copies the handle header for the borrow and
     creates no obligation; the pointee binding keeps its own. *)
  borrow_loads : int list;
  (* Value ids extracted from a field place only to be borrowed by
     the one call that uses them: a value-self method on a field
     container. The extract copies the header for the borrow and
     takes nothing out of the place, so a deferred finisher of the
     whole binding still finishes it exactly once. *)
  borrow_extracts : int list;
}

let must_consume ctx ty =
  Flow_check_mc.must_consume_in ctx.mc ctx.decls ctx.module_name ty

let finish_hint ctx ty =
  match Flow_check_mc.finisher_sigs_of ctx.mc ctx.decls ctx.module_name ty with
  | Some sigs ->
      "using one of: "
      ^ String.concat "; " (List.map (fun sg -> "`" ^ sg ^ "`") sigs)
  | None -> "exactly once"

let taken_paths st sid =
  List.filter_map
    (fun (s, path, final) -> if s = sid then Some (path, final) else None)
    st.taken

let path_join = Flow_check_place.path_join
let path_ancestor = Flow_check_place.path_ancestor
let mc_leaves ctx = Flow_check_place.mc_leaves (must_consume ctx) ctx.decls

(* Every leaf is covered by a taken place: a final take of the
   leaf or an ancestor of it, or a take at or under the leaf
   (finishing the field inside an annotated wrapper). A traversal
   extract of an ancestor covers nothing by itself. *)
let leaves_covered ctx st sid root_ty =
  let leaves = mc_leaves ctx [] "" root_ty in
  leaves <> []
  && List.for_all
       (fun leaf ->
         List.exists
           (fun (path, final) ->
             (final && path_ancestor path leaf) || path_ancestor leaf path)
           (taken_paths st sid))
       leaves

let discharge_root_if_covered ctx st sid root_ty =
  if not (leaves_covered ctx st sid root_ty) then st
  else
    let ss = slot_state st sid in
    match ss.oblig with
    | Live o | Maybe_live o ->
        set_slot
          { st with finished = o.oid :: st.finished }
          sid
          { ss with oblig = Consumed }
    | No_oblig -> set_slot st sid { ss with oblig = Consumed }
    | Consumed -> st

(* The place a value was loaded or extracted from, if any: root
   slot, dot path, root obligation before the extract chain, and
   root type. *)
let place_of st v =
  match List.assoc_opt v.Mir.vid st.extracted with
  | Some place -> Some place
  | None -> (
      match List.assoc_opt v.Mir.vid st.origins with
      | Some sid -> Some (sid, "", (slot_state st sid).oblig, v.Mir.vty)
      | None -> None)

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

(* Finishing a defer snapshot in cleanup discharges the origin
   obligation it was copied from. *)
let discharge_defer_link st sid =
  match List.assoc_opt sid st.defer_links with
  | Some origin when (slot_state st sid).oblig = Consumed ->
      let orig = slot_state st origin in
      set_slot st origin { orig with oblig = Consumed }
  | _ -> st

(* Restoring an obligation a borrow put back must also un-finish
   its span: the extract that covered the root recorded the span
   as finished, and the exit check would otherwise suppress the
   restored obligation if it is then forgotten. *)
let remove_finished st = function
  | Live o | Maybe_live o ->
      let rec drop = function
        | [] -> []
        | oid :: rest -> if oid = o.oid then rest else oid :: drop rest
      in
      { st with finished = drop st.finished }
  | No_oblig | Consumed -> st

(* Finishing a field place through a pointer receiver records the
   final take of that place; the root obligation is discharged
   only once every leaf is covered, so finishing one field of a
   pair does not discharge its sibling. *)
let finish_place ctx st span sid path root_ty =
  if
    List.exists
      (fun (taken_path, _) -> path_ancestor taken_path path)
      (taken_paths st sid)
  then (
    report ctx
      (diag "E0502" span
         "this handle was already taken out of its container, so it cannot be \
          finished again");
    st)
  else
    discharge_defer_link
      (discharge_root_if_covered ctx
         { st with taken = (sid, path, true) :: st.taken }
         sid root_ty)
      sid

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
    ( "mem",
      "Fixed",
      true,
      [ "allocator"; "used"; "remaining"; "owns"; "reset"; "deinit" ] );
    ( "mem",
      "Arena",
      true,
      [ "allocator"; "reserved"; "reset"; "reset_free"; "deinit" ] );
    ( "mem",
      "Gpa",
      false,
      [ "allocator"; "thread_safe_allocator"; "stats"; "deinit" ] );
    ( "mem",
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
  match List.assoc_opt v.Mir.vid st.value_taken with
  | Some (_ :: _) ->
      (* Sibling extraction from a destructured temporary: earlier
         fields already carry their obligations out, and a repeated
         must-consume field is rejected where it is taken. *)
      ()
  | Some [] | None -> (
      match place_of st v with
      | Some (sid, _, _, _)
        when List.exists (fun (s, _, _) -> s = sid) st.taken
             || (slot_state st sid).deferred <> Not_deferred ->
          (* Sibling extraction, and borrowing or reading a place
         whose finish is scheduled by a defer: the cleanup owns
         finishing it, and a move or finish here is rejected
         where it is consumed. *)
          ()
      | _ -> check_value_use ctx st v span)

let consume_value ?(allow_taken = false) ?(allow_pinned = false)
    ?(allow_errdeferred = false) ctx st v span =
  let scheduled kind =
    kind = Deferred
    || kind = Errdeferred && (not allow_errdeferred)
       && match v.Mir.vty with Hir.Ty_error_union _ -> false | _ -> true
  in
  check_value_use ctx st v span;
  (match List.assoc_opt v.Mir.vid st.origins with
  | Some sid
    when must_consume ctx v.Mir.vty && (not allow_taken)
         && List.exists (fun (s, _, _) -> s = sid) st.taken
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
  | Some sid
    when scheduled (slot_state st sid).deferred && must_consume ctx v.Mir.vty ->
      report ctx
        (diag "E0502" span
           (Printf.sprintf
              "`%s` is already scheduled to be finished by a `defer`, so it \
               cannot also be finished or moved here"
              v.Mir.vname))
  | _ -> ());
  (* Consuming a value taken from a field place is the final take
     of that place: it covers the leaves under it, and the root
     obligation is discharged once every leaf is covered. A
     partially taken place cannot be consumed whole. *)
  let st =
    match List.assoc_opt v.Mir.vid st.extracted with
    | Some (sid, path, _, root_ty) when must_consume ctx v.Mir.vty ->
        if
          (not allow_taken)
          && List.exists
               (fun (taken_path, _) ->
                 taken_path <> path && path_ancestor path taken_path)
               (taken_paths st sid)
        then
          report ctx
            (diag "E0502" span
               "this value contains a handle that was already taken out of it, \
                so the whole value cannot be copied or moved now: that would \
                duplicate the taken handle. Finish the remaining handles where \
                they are");
        if scheduled (slot_state st sid).deferred then
          report ctx
            (diag "E0502" span
               (Printf.sprintf
                  "`%s` is already scheduled to be finished by a `defer`, so \
                   it cannot also be finished or moved here"
                  v.Mir.vname));
        let taken =
          (sid, path, true)
          :: List.filter
               (fun (s, taken_path, _) -> not (s = sid && taken_path = path))
               st.taken
        in
        discharge_defer_link
          (discharge_root_if_covered ctx { st with taken } sid root_ty)
          sid
    | Some _ | None -> st
  in
  match value_oblig st v with
  | (Live o | Maybe_live o) as oblig -> (
      ignore (oblig, o);
      let st = set_value st v Consumed in
      (* Consuming a loaded container moves the obligation out of its
         origin slot; extracting one payload does the same. *)
      match List.assoc_opt v.Mir.vid st.origins with
      | Some sid ->
          let ss = slot_state st sid in
          discharge_defer_link
            (set_slot st sid { ss with oblig = Consumed })
            sid
      | None -> st)
  | No_oblig | Consumed -> st

(* Proving the plain member of a union, error union, or optional is
   present proves no handle is inside on this path. The obligation
   is discharged, not consumed: later loads of the same binding on
   this narrowed path stay legal, and no finish is owed at exit. *)
let discharge_value st v =
  let finished =
    match value_oblig st v with
    | Live o | Maybe_live o -> o.oid :: st.finished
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
    | Some (Live o) | Some (Maybe_live o) -> o.oid :: st.finished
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

(* A plain member proves no handle is inside this place on this
   path: record the place as finally taken and discharge the
   root once every leaf is covered, instead of discharging the
   whole root slot for one field. *)
let discharge_place ctx st v =
  match place_of st v with
  | Some (sid, path, _, root_ty) when path <> "" ->
      let taken =
        (sid, path, true)
        :: List.filter
             (fun (s, taken_path, _) -> not (s = sid && taken_path = path))
             st.taken
      in
      discharge_defer_link
        (discharge_root_if_covered ctx
           (set_value { st with taken } v No_oblig)
           sid root_ty)
        sid
  | _ -> discharge_value st v

(* Returning a value taken from a place covers the root slot
   when that final take covers every leaf, as in [return o.p];
   returning one field of a pair leaves the sibling owed. *)
let return_covers_slot ctx st vid sid =
  match List.assoc_opt vid st.extracted with
  | Some (s, path, _, root_ty) when s = sid ->
      let taken =
        (sid, path, true)
        :: List.filter
             (fun (taken_sid, taken_path, _) ->
               not (taken_sid = sid && taken_path = path))
             st.taken
      in
      leaves_covered ctx { st with taken } sid root_ty
  | _ -> false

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
    | Mir.Defer_mark (slot, mark) ->
        let ss = slot_state st slot.Mir.sid in
        let deferred =
          match mark with
          | Mir.Defer_register -> Deferred
          | Mir.Errdefer_register -> Errdeferred
          | Mir.Defer_cleanup -> Cleanup_deferred
        in
        set_slot st slot.Mir.sid { ss with deferred }
    | Mir.Addr_of slot ->
        let ss = slot_state st slot.Mir.sid in
        (match ss.oblig with
        | Consumed
          when (Mir.contains_allocator_owner_ty_in ctx.decls slot.Mir.sty
               || Flow_check_mc.is_bare_annotated ctx.mc ctx.decls
                    ctx.module_name slot.Mir.sty)
               && ss.deferred = Not_deferred
               && not (List.exists (fun (s, _, _) -> s = slot.Mir.sid) st.taken)
          ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "`%s` was already moved or finished, so this %s cannot be \
                     used again"
                    slot.Mir.sname (ty_name slot.Mir.sty)))
        | Consumed
          when (ss.deferred = Deferred || ss.deferred = Errdeferred)
               && Mir.contains_allocator_owner_ty_in ctx.decls slot.Mir.sty ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "`%s` is already scheduled to be finished by a `defer`, so \
                     it cannot also be used or moved here"
                    slot.Mir.sname))
        | Live _ | Maybe_live _ | No_oblig | Consumed -> ());
        st
    | Mir.Load slot -> (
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
               && ss.deferred = Not_deferred
               (* A container with some fields taken out may be loaded
                  again to take a sibling field; extraction rejects a
                  repeated field and whole-value copy rejects any
                  taken field, so this cannot duplicate a handle. *)
               && not (List.exists (fun (s, _, _) -> s = slot.Mir.sid) st.taken)
          ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "`%s` was already finished with, so this %s cannot be used \
                     again"
                    slot.Mir.sname (ty_name slot.Mir.sty)))
        | Maybe_live o
          when must_consume ctx slot.Mir.sty && ss.deferred = Not_deferred ->
            report ctx
              (diag "E0502" span
                 (Printf.sprintf
                    "`%s` may already have been finished with on another path, \
                     so this %s cannot be used here"
                    o.oname (ty_name o.oty)))
        | Live _ | No_oblig | Consumed | Maybe_live _ -> ());
        (* Load of a bare must-consume slot moves the obligation out.
           Container slots keep it until a payload is extracted. *)
        let st =
          if
            (is_bare_hardcoded slot.Mir.sty
            || Flow_check_mc.is_bare_annotated ctx.mc ctx.decls ctx.module_name
                 slot.Mir.sty
            ||
            match (slot.Mir.sty, ss.oblig) with
            | Hir.Ty_fn _, (Live _ | Maybe_live _) -> true
            | _ -> false)
            && ss.deferred = Not_deferred
            && match ss.oblig with Live _ | Maybe_live _ -> true | _ -> false
          then set_slot st slot.Mir.sid { ss with oblig = Consumed }
          else st
        in
        (* Loading a stored conditional result resolves the same
           transfer as branching on the result value directly. *)
        match instr.Mir.iresult with
        | Some result -> (
            match
              List.find_opt
                (fun c -> c.c_result_slot = Some slot.Mir.sid)
                st.conditionals
            with
            | Some c ->
                {
                  st with
                  conditionals =
                    { c with c_result = result.Mir.vid } :: st.conditionals;
                }
            | None -> st)
        | None -> st)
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
                  && (not ctx.container_internal)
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
                      oid =
                        "s" ^ string_of_int slot.Mir.sid ^ "@"
                        ^ string_of_int span.start_off;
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
                    deferred = Not_deferred;
                  }
            | None -> st
          else if is_defer_snapshot then
            match List.assoc_opt v.Mir.vid st.origins with
            | Some sid ->
                let orig = slot_state st sid in
                let st =
                  {
                    st with
                    defer_links =
                      (slot.Mir.sid, sid)
                      :: List.remove_assoc slot.Mir.sid st.defer_links;
                  }
                in
                if is_errdefer_snapshot then
                  (* Errdefer cleanup runs only on an error exit:
                 the origin obligation is still owed on the
                 success path, where it may be returned to
                 the caller. The snapshot finish in cleanup
                 discharges it through the link. *)
                  set_slot st sid
                    {
                      orig with
                      oblig =
                        (match origin_oblig with
                        | (Live _ | Maybe_live _) as o -> o
                        | No_oblig | Consumed -> orig.oblig);
                      deferred = Errdeferred;
                    }
                else
                  set_slot st sid
                    { orig with oblig = Consumed; deferred = Deferred }
            | None -> st
          else st
        in
        let st =
          match oblig with
          | Live o | Maybe_live o -> { st with covered = o.oid :: st.covered }
          | No_oblig | Consumed -> st
        in
        (* A fresh value in the slot starts with no fields taken;
       loop-carried outcome slots extract the same payload name
       on every iteration. *)
        let st =
          {
            st with
            taken =
              List.filter (fun (sid, _, _) -> sid <> slot.Mir.sid) st.taken;
          }
        in
        (* Reassigning a binding whose old value is scheduled by
       a defer snapshot starts a fresh obligation: the
       cleanup finishes the snapshot copy, and the new value
       must be finished or transferred on its own. *)
        let deferred =
          if
            ss.oblig = Consumed
            && (ss.deferred = Deferred || ss.deferred = Cleanup_deferred)
            && not is_defer_snapshot
          then Not_deferred
          else ss.deferred
        in
        let st =
          set_slot st slot.Mir.sid
            { init = Init; oblig; deferred; pinned = false }
        in
        (* Storing a conditional result records where it went, so
       checking the stored binding resolves the transfer. *)
        {
          st with
          conditionals =
            List.map
              (fun c ->
                if c.c_result = v.Mir.vid then
                  { c with c_result_slot = Some slot.Mir.sid }
                else c)
              st.conditionals;
        }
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
                    && (ss.deferred = Deferred || ss.deferred = Errdeferred)
                    && ss.oblig = Consumed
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
                    match List.assoc_opt receiver.Mir.vid st.addr_fields with
                    | Some (_, path, root_ty) when path <> "" ->
                        let st = finish_place ctx st span sid path root_ty in
                        let ss = slot_state st sid in
                        if ss.oblig = Consumed then
                          set_slot st sid { ss with pinned = false }
                        else st
                    | _ ->
                        let finished =
                          match ss.oblig with
                          | Live o | Maybe_live o -> o.oid :: st.finished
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
                | Hir.Ty_pointer _, Some sid -> (
                    let ss = slot_state acc sid in
                    if ss.deferred = Deferred || ss.deferred = Errdeferred then
                      report ctx
                        (diag "E0502" span
                           (Printf.sprintf
                              "`%s` is already scheduled to be finished by a \
                               `defer`, so it cannot also be finished or moved \
                               here"
                              (match String.split_on_char '.' arg.Mir.vname with
                              | "addr" :: rest -> String.concat "." rest
                              | _ -> arg.Mir.vname)));
                    if
                      (match List.assoc_opt arg.Mir.vid acc.addr_fields with
                        | Some (_, path, _) -> path = ""
                        | None -> true)
                      && List.exists (fun (s, _, _) -> s = sid) acc.taken
                    then
                      report ctx
                        (diag "E0502" span
                           "this value contains a handle that was already \
                            taken out of it, so the whole value cannot be \
                            finished now: that would finish the taken handle \
                            twice. Finish the remaining handles where they are");
                    match List.assoc_opt arg.Mir.vid acc.addr_fields with
                    | Some (_, path, root_ty) when path <> "" ->
                        let acc = finish_place ctx acc span sid path root_ty in
                        let ss = slot_state acc sid in
                        if ss.oblig = Consumed then
                          set_slot acc sid { ss with pinned = false }
                        else acc
                    | _ ->
                        let finished =
                          match ss.oblig with
                          | Live o | Maybe_live o -> o.oid :: acc.finished
                          | No_oblig | Consumed -> acc.finished
                        in
                        set_slot { acc with finished } sid
                          { ss with oblig = Consumed; pinned = false })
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
              let conditional_result =
                match conditional_op_of_path path with
                | Some (value_index, bool_result)
                  when arg_index = value_index && must_consume ctx arg.Mir.vty
                  -> (
                    match value_oblig acc arg with
                    | Live o -> (
                        match
                          ( List.assoc_opt arg.Mir.vid acc.origins,
                            instr.Mir.iresult )
                        with
                        | Some sid, Some result
                          when List.assoc_opt arg.Mir.vid acc.extracted = None
                               && (slot_state acc sid).deferred = Not_deferred
                               && not
                                    (List.exists
                                       (fun (s, _, _) -> s = sid)
                                       acc.taken) ->
                            let ss = slot_state acc sid in
                            let acc = set_value acc arg Consumed in
                            Some
                              {
                                (set_slot acc sid
                                   { ss with oblig = Maybe_live o })
                                with
                                conditionals =
                                  {
                                    c_result = result.Mir.vid;
                                    c_result_slot = None;
                                    c_slot = sid;
                                    c_oblig = o;
                                    c_bool = bool_result;
                                    c_span = span;
                                    c_resolved = false;
                                  }
                                  :: acc.conditionals;
                              }
                        | _ ->
                            report ctx
                              (diag "E0501" span
                                 "this element has no binding to hand it \
                                  back                                   to if \
                                  insertion fails, so it would be \
                                  lost                                   on \
                                  the failure path. Bind it first, \
                                  for                                   \
                                  example `var elem = ...`, insert \
                                  `elem`,                                   \
                                  and check the result: on failure `elem` \
                                  is                                   still \
                                  yours to finish exactly once");
                            Some (consume_value ctx acc arg span))
                    | Maybe_live _ | No_oblig | Consumed -> None)
                | _ -> None
              in
              match conditional_result with
              | Some acc -> acc
              | None ->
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
                    (* A borrow of a place creates no obligation and
                 discharges none: the extracted value is put back
                 exactly as it was. Untake its path, discharge
                 the extracted value, and restore the root
                 obligation the extract chain had consumed, if
                 any. A borrowed receiver restores to no
                 obligation, a partially taken aggregate keeps
                 its root obligation, and a temporary with no
                 place keeps its obligation and is reported if
                 forgotten. *)
                    match List.assoc_opt arg.Mir.vid acc.extracted with
                    | Some (sid, path, restore, _) -> (
                        if
                          List.exists
                            (fun (taken_path, _) ->
                              taken_path <> path
                              && path_ancestor path taken_path)
                            (taken_paths acc sid)
                        then
                          report ctx
                            (diag "E0502" span
                               "this value contains a handle that was already \
                                taken out of it, so the whole value cannot be \
                                borrowed now: that would duplicate the taken \
                                handle. Finish the remaining handles where \
                                they are");
                        let acc =
                          {
                            acc with
                            taken =
                              List.filter
                                (fun (s, taken_path, _) ->
                                  not (s = sid && taken_path = path))
                                acc.taken;
                          }
                        in
                        let acc = set_value acc arg Consumed in
                        let ss = slot_state acc sid in
                        match ss.oblig with
                        | Consumed ->
                            set_slot
                              (remove_finished acc restore)
                              sid
                              { ss with oblig = restore }
                        | Live _ | Maybe_live _ | No_oblig -> acc)
                    | None -> (
                        match List.assoc_opt arg.Mir.vid acc.addr_fields with
                        | Some (sid, path, _)
                          when path <> ""
                               && List.exists
                                    (fun (taken_path, _) ->
                                      path_ancestor taken_path path)
                                    (taken_paths acc sid) ->
                            report ctx
                              (diag "E0502" span
                                 "this handle was already taken out of its \
                                  container, so it cannot be borrowed again");
                            acc
                        | _ -> (
                            (* The load moved the obligation out of its
                         slot; a borrow puts the same obligation
                         back, not a fresh one. *)
                            match List.assoc_opt arg.Mir.vid acc.origins with
                            | Some sid -> (
                                if
                                  must_consume ctx arg.Mir.vty
                                  && List.exists
                                       (fun (s, _, _) -> s = sid)
                                       acc.taken
                                  && not
                                       (is_bare_hardcoded arg.Mir.vty
                                       || Flow_check_mc.is_bare_annotated ctx.mc
                                            ctx.decls ctx.module_name
                                            arg.Mir.vty)
                                then
                                  report ctx
                                    (diag "E0502" span
                                       "this value contains a handle that was \
                                        already taken out of it, so the whole \
                                        value cannot be borrowed now: that \
                                        would duplicate the taken handle. \
                                        Finish the remaining handles where \
                                        they are");
                                let ss = slot_state acc sid in
                                let oblig = value_oblig acc arg in
                                let acc =
                                  match oblig with
                                  | Live _ | Maybe_live _ ->
                                      set_value acc arg Consumed
                                  | No_oblig | Consumed -> acc
                                in
                                match (ss.oblig, oblig) with
                                | Consumed, (Live _ | Maybe_live _)
                                  when ss.deferred <> Deferred
                                       && not
                                            (List.exists
                                               (fun (s, _, _) -> s = sid)
                                               acc.taken) ->
                                    set_slot
                                      (remove_finished acc oblig)
                                      sid { ss with oblig }
                                | _ -> acc)
                            | None -> acc))
                  else
                    let acc =
                      let is_finish =
                        Flow_check_mc.classify_call ctx.mc ctx.decls
                          ctx.module_name path args arg_index arg.Mir.vty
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
                            { acc with finished = o.oid :: acc.finished }
                          else { acc with covered = o.oid :: acc.covered }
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
              else if
                (* Writing a field through a pointer receiver is
               not an out-parameter write of the whole root:
               the root obligation stays where it was. *)
                match List.assoc_opt arg.Mir.vid acc.addr_fields with
                | Some (_, path, _) -> path <> ""
                | None -> false
              then acc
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
                              oid =
                                "s" ^ string_of_int sid ^ "@"
                                ^ string_of_int span.start_off;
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
          (* Replacing a field place that still holds a live
         handle would drop the old obligation. Replacing a
         place whose leaves are all taken out and finished
         starts a fresh obligation for the new value. *)
          match List.assoc_opt addr.Mir.vid st.addr_fields with
          | Some (sid, path, root_ty)
            when path <> "" && must_consume ctx v.Mir.vty ->
              let ss = slot_state st sid in
              let field =
                match List.rev (String.split_on_char '.' path) with
                | last :: _ -> last
                | [] -> path
              in
              let leaves_under =
                List.filter
                  (fun leaf ->
                    path_ancestor path leaf || path_ancestor leaf path)
                  (mc_leaves ctx [] "" root_ty)
              in
              let covered =
                leaves_under <> []
                && List.for_all
                     (fun leaf ->
                       List.exists
                         (fun (taken_path, final) ->
                           (final && path_ancestor taken_path leaf)
                           || path_ancestor leaf taken_path)
                         (taken_paths st sid))
                     leaves_under
              in
              if
                List.exists
                  (fun (taken_path, _) ->
                    taken_path <> path && path_ancestor taken_path path)
                  (taken_paths st sid)
              then (
                report ctx
                  (diag "E0502" span
                     "this handle was already taken out of its container, so \
                      it cannot be replaced here");
                st)
              else if covered then
                let st =
                  {
                    st with
                    taken =
                      List.filter
                        (fun (s, taken_path, _) ->
                          not (s = sid && path_ancestor path taken_path))
                        st.taken;
                  }
                in
                match ss.oblig with
                | Live _ | Maybe_live _ -> st
                | No_oblig | Consumed ->
                    set_slot st sid
                      {
                        ss with
                        oblig =
                          Live
                            {
                              oid =
                                "s" ^ string_of_int sid ^ "." ^ path ^ "@"
                                ^ string_of_int span.start_off;
                              ospan = span;
                              oname = field;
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
                            "field `%s` is overwritten before the %s it holds \
                             is finished with. Finish the old value first, or \
                             transfer it out before replacing it"
                            field (ty_name v.Mir.vty)))
                | Consumed ->
                    report ctx
                      (diag "E0502" span
                         (Printf.sprintf
                            "`%s` was already finished with, so this %s cannot \
                             be used again"
                            addr.Mir.vname (ty_name root_ty)))
                | No_oblig -> ());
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
          && (not ctx.container_internal)
          && (not (List.mem_assoc addr.Mir.vid st.addr_slots))
          && not (List.mem addr.Mir.vid ctx.param_values)
        then
          report ctx
            (storage_diag span "heap slice or pointer storage" v.Mir.vty);
        consume_value ctx st v span
    | Mir.Aggregate (_, vs) ->
        (match instr.Mir.iresult with
        | Some result
          when (not ctx.container_internal)
               && Flow_check_mc.contains_retained_form_in ctx.mc ctx.decls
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
    | Mir.Make_error_union (v, false) ->
        (* Wrapping the success value is the transfer errdefer
       exists for: cleanup runs only on the error exit, so
       the caller becomes the owner on this path. *)
        consume_value ~allow_errdeferred:true ctx st v span
    | Mir.Make_optional (Some v) ->
        (* Wrapping in an optional is the same transfer shape as
       wrapping in an error union when the optional is then
       returned: errdefer cleanup runs only on the error exit,
       so the wrapped value becomes the caller's on success. *)
        consume_value ~allow_errdeferred:true ctx st v span
    | Mir.Make_error_union (v, true) -> consume_value ctx st v span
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
          | Some _ | None -> (
              match place_of st v with
              | Some (sid, path, _, root_ty) when path <> "" ->
                  let taken =
                    (sid, path, true)
                    :: List.filter
                         (fun (s, taken_path, _) ->
                           not (s = sid && taken_path = path))
                         st.taken
                  in
                  discharge_defer_link
                    (discharge_root_if_covered ctx
                       (set_value { st with taken } v No_oblig)
                       sid root_ty)
                    sid
              | _ -> discharge_value st v)
        else
          match instr.Mir.iresult with
          | Some result
            when must_consume ctx result.Mir.vty
                 && List.mem result.Mir.vid ctx.borrow_extracts -> (
              check_extract_use ctx st v span;
              let st = set_value st v No_oblig in
              (* A traversal extract on the way to this field
             ([o.p] before [o.p.a]) marked the prefix taken;
             the borrow takes nothing, so put the prefix back
             unless a sibling under it was really taken. *)
              match place_of st v with
              | Some (sid, prefix, _, _) when prefix <> "" ->
                  if
                    List.exists
                      (fun (s, taken_path, _) ->
                        s = sid && taken_path <> prefix
                        && path_ancestor prefix taken_path)
                      st.taken
                  then st
                  else
                    {
                      st with
                      taken =
                        List.filter
                          (fun (s, taken_path, _) ->
                            not (s = sid && taken_path = prefix))
                          st.taken;
                    }
              | _ -> st)
          | Some result when must_consume ctx result.Mir.vty ->
              check_extract_use ctx st v span;
              (match place_of st v with
              | Some (sid, _, _, _)
                when (slot_state st sid).pinned
                     && Mir.contains_allocator_owner_ty_in ctx.decls
                          result.Mir.vty ->
                  report ctx (pin_diag span v.Mir.vname result.Mir.vty)
              | _ -> ());
              (* Taking a must-consume element out of a place
             records that path as taken; sibling paths stay
             available, so [pair.0] then [pair.1] and
             [o.p.a] then [o.p.b] work and a second take of
             the same path fails. A traversal extract is
             refined by the nested extract that follows it:
             [o.p] on the way to [o.p.a] takes [p], then
             [a] replaces that with [p.a]. *)
              let st =
                match place_of st v with
                | Some (sid, prefix, _, root_ty) ->
                    let path = path_join prefix field in
                    if
                      List.exists
                        (fun (taken_path, _) ->
                          taken_path <> prefix && path_ancestor taken_path path)
                        (taken_paths st sid)
                    then (
                      report ctx
                        (diag "E0502" span
                           "this handle was already taken out of its \
                            container, so it cannot be taken out again");
                      (* Error recovery: drop the taken entry so
                     the rest of this place chain does not
                     cascade the same diagnostic. *)
                      {
                        st with
                        taken =
                          List.filter
                            (fun (s, taken_path, _) ->
                              not (s = sid && path_ancestor taken_path path))
                            st.taken;
                      })
                    else
                      let taken =
                        (sid, path, false)
                        :: List.filter
                             (fun (s, taken_path, _) ->
                               not
                                 (s = sid && prefix <> "" && taken_path = prefix))
                             st.taken
                      in
                      discharge_root_if_covered ctx { st with taken } sid
                        root_ty
                | None -> st
              in
              (* The container value is refined into the extracted
             value; discharge it when the extracted fields
             cover every must-consume leaf of the container,
             so a forgotten temporary reports once. A partial
             extraction keeps the container obligation for
             the siblings, and the fields taken out of a
             placeless temporary are recorded so destructuring
             [make(), make()] discharges the tuple once both
             handles are out, while taking one field twice is
             still rejected. *)
              let taken_fields =
                Option.value
                  (List.assoc_opt v.Mir.vid st.value_taken)
                  ~default:[]
              in
              if
                place_of st0 v = None
                && List.exists
                     (fun taken -> path_ancestor taken field)
                     taken_fields
              then
                report ctx
                  (diag "E0502" span
                     "this handle was already taken out of its container, so \
                      it cannot be taken out again");
              let taken_fields = field :: taken_fields in
              let st =
                if place_of st0 v <> None then st
                else
                  {
                    st with
                    value_taken =
                      (v.Mir.vid, taken_fields)
                      :: List.remove_assoc v.Mir.vid st.value_taken;
                  }
              in
              let leaves = mc_leaves ctx [] "" v.Mir.vty in
              if
                place_of st0 v <> None
                || leaves <> []
                   && List.for_all
                        (fun leaf ->
                          List.exists
                            (fun taken -> path_ancestor taken leaf)
                            taken_fields)
                        leaves
              then set_value st v Consumed
              else st
          | Some _ | None -> (
              check_extract_use ctx st v span;
              (* Reading a plain field borrows the place it came
             from: put the extracted place back exactly as a
             borrow call does, and put a bare handle load back
             into its slot for the finish still owed. *)
              match List.assoc_opt v.Mir.vid st.extracted with
              | Some (sid, path, restore, _) -> (
                  let st =
                    {
                      st with
                      taken =
                        List.filter
                          (fun (s, taken_path, _) ->
                            not (s = sid && taken_path = path))
                          st.taken;
                    }
                  in
                  let st = set_value st v Consumed in
                  let ss = slot_state st sid in
                  match ss.oblig with
                  | Consumed ->
                      set_slot
                        (remove_finished st restore)
                        sid
                        { ss with oblig = restore }
                  | Live _ | Maybe_live _ | No_oblig -> st)
              | None -> (
                  match
                    (value_oblig st v, List.assoc_opt v.Mir.vid st.origins)
                  with
                  | (Live o | Maybe_live o), Some sid
                    when must_consume ctx v.Mir.vty
                         && (is_bare_hardcoded v.Mir.vty
                            || Flow_check_mc.is_bare_annotated ctx.mc ctx.decls
                                 ctx.module_name v.Mir.vty)
                         && (slot_state st sid).oblig = Consumed
                         && not
                              (List.exists (fun (s, _, _) -> s = sid) st.taken)
                    ->
                      let ss = slot_state st sid in
                      if ss.deferred <> Not_deferred then st
                      else
                        set_slot (set_value st v No_oblig) sid
                          { ss with oblig = Live o }
                  | _ -> st)))
    | Mir.Load_ptr v -> (
        (* Copying a handle out of slice, array, or pointer storage
       duplicates the obligation: the element stays in place and
       can be copied out and finished again. The one exception is
       the receiver adjustment for a value-self method on a [*T]
       receiver, whose load is used once, by a borrowing call,
       and never retained. *)
        match instr.Mir.iresult with
        | Some result when List.mem result.Mir.vid ctx.borrow_loads ->
            check_value_use ctx st v span;
            st
        | Some result
          when must_consume ctx result.Mir.vty && not ctx.container_internal ->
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
        | Some _ when must_consume ctx v.Mir.vty -> discharge_place ctx st v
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
        | Some _ when must_consume ctx v.Mir.vty -> discharge_place ctx st v
        | Some _ | None ->
            check_value_use ctx st v span;
            st)
    | Mir.Intrinsic ("drop_value", _, _, [ v ]) ->
        (* Dropping a value finishes it exactly once: the generated
       finish for its handle kind, which is how container
       teardown, replacement, and queued discard discharge an
       element obligation inside the container bodies. *)
        let st =
          match value_oblig st v with
          | Live o | Maybe_live o -> { st with finished = o.oid :: st.finished }
          | No_oblig | Consumed -> st
        in
        consume_value ctx st v span
    | Mir.Closure (_, captures) ->
        List.iter
          (fun v ->
            if
              (not ctx.container_internal)
              && Flow_check_mc.contains_retained_form_in ctx.mc ctx.decls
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
        | Mir.Load_ptr _
          when List.mem result.Mir.vid ctx.borrow_loads
               || ctx.container_internal ->
            (* A container body loading its own slot borrows the
               element header: the slot keeps ownership until the
               body explicitly drops the value, transfers it out,
               or zeroes the slot after moving it. Inspecting an
               entry, or rehashing it into new storage, therefore
               creates no second obligation to finish. *)
            No_oblig
        | Mir.Extract _ when List.mem result.Mir.vid ctx.borrow_extracts ->
            No_oblig
        | _ ->
            Live
              {
                oid = "v" ^ string_of_int result.Mir.vid;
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
              when List.exists (fun (s, _, _) -> s = slot.Mir.sid) st.taken ->
                Live
                  {
                    oid = "s" ^ string_of_int slot.Mir.sid;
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
          match place_of st0 v with
          | Some (sid, prefix, restore, root_ty) ->
              let is_enum_or_union =
                match v.Mir.vty with
                | Hir.Ty_union _ -> true
                | Hir.Ty_named path ->
                    List.exists
                      (function
                        | Mir.Decl_enum (n, _, _, _) -> (
                            n = Mir.decl_key path
                            || n = String.concat "." path
                            ||
                            match
                              (String.split_on_char '\x00' n, List.rev path)
                            with
                            | [ _; decl_name ], last :: _ -> decl_name = last
                            | _ -> false)
                        | Mir.Decl_struct _ | Mir.Decl_alias _ -> false)
                      ctx.decls
                | _ -> false
              in
              let path =
                if is_enum_or_union then prefix else path_join prefix field
              in
              {
                st with
                extracted =
                  (result.Mir.vid, (sid, path, restore, root_ty))
                  :: List.remove_assoc result.Mir.vid st.extracted;
              }
          | None -> st)
      | Mir.Convert (v, _)
      | Mir.Unwrap_error v
      | Mir.Unwrap_optional v
      | Mir.Make_error_union (v, false)
      | Mir.Make_optional (Some v) -> (
          match List.assoc_opt v.Mir.vid st0.extracted with
          | Some place ->
              {
                st with
                extracted =
                  (result.Mir.vid, place)
                  :: List.remove_assoc result.Mir.vid st.extracted;
              }
          | None -> (
              match List.assoc_opt v.Mir.vid st.origins with
              | Some sid ->
                  {
                    st with
                    origins =
                      (result.Mir.vid, sid)
                      :: List.remove_assoc result.Mir.vid st.origins;
                  }
              | None -> st))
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
            addr_fields =
              (result.Mir.vid, (slot.Mir.sid, "", slot.Mir.sty))
              :: List.remove_assoc result.Mir.vid st.addr_fields;
          }
      | (Mir.Field_addr (base, _) | Mir.Index_addr (base, _)) as desc ->
          let field =
            match desc with Mir.Field_addr (_, f) -> f | _ -> "<index>"
          in
          let st =
            match List.assoc_opt base.Mir.vid st.addr_slots with
            | Some sid ->
                let prefix, root_ty =
                  match List.assoc_opt base.Mir.vid st.addr_fields with
                  | Some (_, prefix, root_ty) -> (prefix, root_ty)
                  | None ->
                      ( "",
                        match base.Mir.vty with
                        | Hir.Ty_pointer inner -> inner
                        | ty -> ty )
                in
                {
                  st with
                  addr_slots =
                    (result.Mir.vid, sid)
                    :: List.remove_assoc result.Mir.vid st.addr_slots;
                  addr_fields =
                    (result.Mir.vid, (sid, path_join prefix field, root_ty))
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
            addr_fields =
              (result.Mir.vid, (slot.Mir.sid, "", slot.Mir.sty))
              :: List.remove_assoc result.Mir.vid st.addr_fields;
          }
      | (Mir.Field_addr (base, _) | Mir.Index_addr (base, _)) as desc ->
          let field =
            match desc with Mir.Field_addr (_, f) -> f | _ -> "<index>"
          in
          let st =
            match List.assoc_opt base.Mir.vid st.addr_slots with
            | Some sid ->
                let prefix, root_ty =
                  match List.assoc_opt base.Mir.vid st.addr_fields with
                  | Some (_, prefix, root_ty) -> (prefix, root_ty)
                  | None ->
                      ( "",
                        match base.Mir.vty with
                        | Hir.Ty_pointer inner -> inner
                        | ty -> ty )
                in
                {
                  st with
                  addr_slots =
                    (result.Mir.vid, sid)
                    :: List.remove_assoc result.Mir.vid st.addr_slots;
                  addr_fields =
                    (result.Mir.vid, (sid, path_join prefix field, root_ty))
                    :: List.remove_assoc result.Mir.vid st.addr_fields;
                }
            | None -> st
          in
          if List.mem base.Mir.vid st.global_addrs then
            { st with global_addrs = result.Mir.vid :: st.global_addrs }
          else st
      | _ -> st)
  | None -> st
