(* Allocation helpers return allocator-owned memory: its provenance
   is the allocator, not the frame that holds the Allocator value,
   so no parameter flows into the result. View constructors
   (bytes_as_slice, slice_from_ptr, and friends) are not in this
   list; their summaries keep the input provenance. *)
let is_mem_allocation_name name =
  let name =
    match String.index_opt name '$' with
    | Some i -> String.sub name 0 i
    | None -> name
  in
  let bare =
    if String.starts_with ~prefix:"mem." name then
      String.sub name 4 (String.length name - 4)
    else name
  in
  List.mem bare
    [
      "alloc_bytes";
      "alloc_bytes_uninit";
      "remap_bytes";
      "alloc_slice";
      "alloc_slice_init";
      "alloc_slice_uninit";
      "resize_slice";
      "resize_slice_init";
      "remap_slice";
      "remap_slice_init";
      "grow_slice";
      "grow_slice_init";
      "create";
      "create_init";
      "create_uninit";
      "dupe";
      "dupe_str";
      "empty_slice";
      "dangling_ptr";
    ]

module IntMap = Map.Make (Int)
module IntSet = Set.Make (Int)
module StringMap = Map.Make (String)

(* Summary lookup by qualified name, falling back to the last path
   segment: call paths may carry a canonical module identity while
   summary keys use the short qualified name. Indexed once per
   module: the list version rescanned every summary (splitting each
   key) for every call instruction of every fixpoint round. First
   entry wins, as with the association list. *)
type 'a summaries = { exact : 'a StringMap.t; by_last : 'a StringMap.t }

let strip_hash name =
  match String.index_opt name '$' with
  | Some i -> String.sub name 0 i
  | None -> name

let last_segment key =
  strip_hash
    (match List.rev (String.split_on_char '.' key) with
    | x :: _ -> x
    | [] -> key)

let summaries_of_list entries =
  List.fold_left
    (fun acc (key, value) ->
      let exact =
        if StringMap.mem key acc.exact then acc.exact
        else StringMap.add key value acc.exact
      in
      let last = last_segment key in
      let by_last =
        if StringMap.mem last acc.by_last then acc.by_last
        else StringMap.add last value acc.by_last
      in
      { exact; by_last })
    { exact = StringMap.empty; by_last = StringMap.empty }
    entries

let lookup_summary summaries path =
  let last = strip_hash (match List.rev path with x :: _ -> x | [] -> "") in
  match StringMap.find_opt (String.concat "." path) summaries.exact with
  | Some _ as found -> found
  | None -> (
      match StringMap.find_opt last summaries.exact with
      | Some _ as found -> found
      | None -> StringMap.find_opt last summaries.by_last)

let fn_refs_of (fn : Mir.fn) =
  List.concat_map
    (fun (block : Mir.block) ->
      List.filter_map
        (fun (instr : Mir.instr) ->
          match (instr.Mir.idesc, instr.Mir.iresult) with
          | (Mir.Fn_ref path | Mir.Fn_value path), Some result ->
              Some (result.Mir.vid, path)
          | _ -> None)
        block.Mir.binstrs)
    fn.Mir.fblocks

let summary_of decls summaries (fn : Mir.fn) =
  if is_mem_allocation_name fn.Mir.fname then []
  else
    let value_sources =
      ref
        (List.fold_left
           (fun acc (i, (p : Mir.value)) -> IntMap.add p.Mir.vid [ i ] acc)
           IntMap.empty
           (List.mapi (fun i p -> (i, p)) fn.Mir.fparams))
    in
    let slot_sources = ref IntMap.empty in
    let fn_refs =
      List.fold_left
        (fun acc (block : Mir.block) ->
          List.fold_left
            (fun acc (instr : Mir.instr) ->
              match (instr.Mir.idesc, instr.Mir.iresult) with
              | (Mir.Fn_ref path | Mir.Fn_value path), Some result ->
                  IntMap.add result.Mir.vid path acc
              | _ -> acc)
            acc block.Mir.binstrs)
        IntMap.empty fn.Mir.fblocks
    in
    let sources_of (v : Mir.value) =
      Option.value (IntMap.find_opt v.Mir.vid !value_sources) ~default:[]
    in
    let union lists = List.sort_uniq compare (List.concat lists) in
    let instrs =
      List.concat_map (fun (b : Mir.block) -> b.Mir.binstrs) fn.Mir.fblocks
    in
    let blocks_by_id =
      List.fold_left
        (fun acc (b : Mir.block) -> IntMap.add b.Mir.bid b acc)
        IntMap.empty fn.Mir.fblocks
    in
    for _ = 1 to 6 do
      List.iter
        (fun (instr : Mir.instr) ->
          let set_result sources =
            match instr.Mir.iresult with
            | Some result ->
                let old = sources_of result in
                value_sources :=
                  IntMap.add result.Mir.vid
                    (union [ old; sources ])
                    !value_sources
            | None -> ()
          in
          match instr.Mir.idesc with
          | Mir.Store (slot, v) ->
              let old =
                Option.value
                  (IntMap.find_opt slot.Mir.sid !slot_sources)
                  ~default:[]
              in
              slot_sources :=
                IntMap.add slot.Mir.sid
                  (union [ old; sources_of v ])
                  !slot_sources
          | Mir.Load slot ->
              set_result
                (Option.value
                   (IntMap.find_opt slot.Mir.sid !slot_sources)
                   ~default:[])
          | Mir.Call (callee, args, _) -> (
              let path =
                Option.value
                  (IntMap.find_opt callee.Mir.vid fn_refs)
                  ~default:[ callee.Mir.vname ]
              in
              match lookup_summary summaries path with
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
          | Mir.Load_ptr v -> (
              match instr.Mir.iresult with
              | Some result when Mir.has_ref_ty_in decls result.Mir.vty ->
                  set_result (sources_of v)
              | _ -> ())
          | Mir.Extract (v, _)
          | Mir.Convert (v, _)
          | Mir.Make_optional (Some v)
          | Mir.Make_error_union (v, _)
          | Mir.Unwrap_error v
          | Mir.Unwrap_optional v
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
              match IntMap.find_opt bid blocks_by_id with
              | Some succ when List.length args = List.length succ.Mir.bparams
                ->
                  List.iter2
                    (fun arg param ->
                      let old = sources_of param in
                      value_sources :=
                        IntMap.add param.Mir.vid
                          (union [ old; sources_of arg ])
                          !value_sources)
                    args succ.Mir.bparams
              | _ -> ())
            edges)
        fn.Mir.fblocks
    done;
    union
      (List.filter_map
         (fun (block : Mir.block) ->
           match block.Mir.bterm.Mir.tdesc with
           | Mir.Return (Some v) when Mir.has_ref_ty_in decls v.Mir.vty ->
               Some (sources_of v)
           | _ -> None)
         fn.Mir.fblocks)

(* Out-parameter summary: (source param, out param) pairs where the
   source value may be stored through the out pointer. *)
let out_summary_of decls out_summaries (fn : Mir.fn) =
  let value_sources =
    ref
      (List.fold_left
         (fun acc (i, (p : Mir.value)) -> IntMap.add p.Mir.vid [ i ] acc)
         IntMap.empty
         (List.mapi (fun i p -> (i, p)) fn.Mir.fparams))
  in
  let slot_sources = ref IntMap.empty in
  let sources_of (v : Mir.value) =
    Option.value (IntMap.find_opt v.Mir.vid !value_sources) ~default:[]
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
                IntMap.add result.Mir.vid
                  (union [ old; sources ])
                  !value_sources
          | None -> ()
        in
        match instr.Mir.idesc with
        | Mir.Store (slot, v) ->
            let old =
              Option.value
                (IntMap.find_opt slot.Mir.sid !slot_sources)
                ~default:[]
            in
            slot_sources :=
              IntMap.add slot.Mir.sid
                (union [ old; sources_of v ])
                !slot_sources
        | Mir.Load slot ->
            set_result
              (Option.value
                 (IntMap.find_opt slot.Mir.sid !slot_sources)
                 ~default:[])
        | Mir.Aggregate (_, vs) -> set_result (union (List.map sources_of vs))
        | Mir.Closure (_, captures) ->
            set_result (union (List.map sources_of captures))
        | Mir.Load_ptr v -> (
            match instr.Mir.iresult with
            | Some result when Mir.has_ref_ty_in decls result.Mir.vty ->
                set_result (sources_of v)
            | _ -> ())
        | Mir.Extract (v, _)
        | Mir.Convert (v, _)
        | Mir.Make_optional (Some v)
        | Mir.Make_error_union (v, _)
        | Mir.Unwrap_error v
        | Mir.Unwrap_optional v
        | Mir.Make_slice (v, _, _)
        | Mir.Field_addr (v, _)
        | Mir.Index_addr (v, _) ->
            set_result (sources_of v)
        | _ -> ())
      instrs
  done;
  let pairs = ref [] in
  List.iter
    (fun (instr : Mir.instr) ->
      match instr.Mir.idesc with
      | Mir.Store_ptr (addr, v) when Mir.has_ref_ty_in decls v.Mir.vty ->
          List.iter
            (fun out_i ->
              List.iter
                (fun src_i ->
                  if src_i <> out_i then pairs := (src_i, out_i) :: !pairs)
                (sources_of v))
            (sources_of addr)
      | _ -> ())
    instrs;
  let fn_refs = fn_refs_of fn in
  List.iter
    (fun (instr : Mir.instr) ->
      match instr.Mir.idesc with
      | Mir.Call (callee, args, _) -> (
          match List.assoc_opt callee.Mir.vid fn_refs with
          | Some path -> (
              match lookup_summary out_summaries path with
              | Some callee_pairs ->
                  List.iter
                    (fun (src_i, out_i) ->
                      match
                        (List.nth_opt args src_i, List.nth_opt args out_i)
                      with
                      | Some src, Some out ->
                          List.iter
                            (fun o ->
                              List.iter
                                (fun i ->
                                  if i <> o then pairs := (i, o) :: !pairs)
                                (sources_of src))
                            (sources_of out)
                      | _ -> ())
                    callee_pairs
              | None -> ())
          | None -> ())
      | _ -> ())
    instrs;
  List.sort_uniq compare !pairs

(* Global-escape summary: parameter indices whose value may be stored
   into a module global, so callers must not pass frame-local values. *)
let global_escape_of decls global_summaries (fn : Mir.fn) =
  let value_sources =
    ref
      (List.fold_left
         (fun acc (i, (p : Mir.value)) -> IntMap.add p.Mir.vid [ i ] acc)
         IntMap.empty
         (List.mapi (fun i p -> (i, p)) fn.Mir.fparams))
  in
  let slot_sources = ref IntMap.empty in
  let global_addrs = ref IntSet.empty in
  let sources_of (v : Mir.value) =
    Option.value (IntMap.find_opt v.Mir.vid !value_sources) ~default:[]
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
                IntMap.add result.Mir.vid
                  (union [ old; sources ])
                  !value_sources
          | None -> ()
        in
        match instr.Mir.idesc with
        | Mir.Global_ref _ -> (
            match instr.Mir.iresult with
            | Some result ->
                global_addrs := IntSet.add result.Mir.vid !global_addrs
            | None -> ())
        | Mir.Field_addr (v, _) | Mir.Index_addr (v, _) -> (
            set_result (sources_of v);
            match instr.Mir.iresult with
            | Some result when IntSet.mem v.Mir.vid !global_addrs ->
                global_addrs := IntSet.add result.Mir.vid !global_addrs
            | _ -> ())
        | Mir.Store (slot, v) ->
            let old =
              Option.value
                (IntMap.find_opt slot.Mir.sid !slot_sources)
                ~default:[]
            in
            slot_sources :=
              IntMap.add slot.Mir.sid
                (union [ old; sources_of v ])
                !slot_sources
        | Mir.Load slot ->
            set_result
              (Option.value
                 (IntMap.find_opt slot.Mir.sid !slot_sources)
                 ~default:[])
        | Mir.Aggregate (_, vs) -> set_result (union (List.map sources_of vs))
        | Mir.Closure (_, captures) ->
            set_result (union (List.map sources_of captures))
        | Mir.Load_ptr v -> (
            match instr.Mir.iresult with
            | Some result when Mir.has_ref_ty_in decls result.Mir.vty ->
                set_result (sources_of v)
            | _ -> ())
        | Mir.Extract (v, _)
        | Mir.Convert (v, _)
        | Mir.Make_optional (Some v)
        | Mir.Make_error_union (v, _)
        | Mir.Unwrap_error v
        | Mir.Unwrap_optional v
        | Mir.Make_slice (v, _, _) ->
            set_result (sources_of v)
        | _ -> ())
      instrs
  done;
  let escaping = ref [] in
  List.iter
    (fun (instr : Mir.instr) ->
      match instr.Mir.idesc with
      | Mir.Store_ptr (addr, v)
        when IntSet.mem addr.Mir.vid !global_addrs
             && Mir.has_ref_ty_in decls v.Mir.vty ->
          escaping := union [ !escaping; sources_of v ]
      | _ -> ())
    instrs;
  let fn_refs = fn_refs_of fn in
  List.iter
    (fun (instr : Mir.instr) ->
      match instr.Mir.idesc with
      | Mir.Call (callee, args, _) -> (
          match List.assoc_opt callee.Mir.vid fn_refs with
          | Some path -> (
              match lookup_summary global_summaries path with
              | Some idxs ->
                  List.iter
                    (fun i ->
                      match List.nth_opt args i with
                      | Some arg ->
                          escaping := union [ !escaping; sources_of arg ]
                      | None -> ())
                    idxs
              | None -> ())
          | None -> ())
      | _ -> ())
    instrs;
  !escaping

(* Unknown-callee summary: parameter indices that may be forwarded to
   a function value, an extern, or a callee whose summary is unknown.
   Such a parameter is not borrow-only (decision 0088 section 4), so a
   callback-bound place may not be passed for it. *)
let unknown_summary_of decls unknown_summaries (fn : Mir.fn) =
  let value_sources =
    ref (List.mapi (fun i (p : Mir.value) -> (p.Mir.vid, [ i ])) fn.Mir.fparams)
  in
  let slot_sources = ref [] in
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
        | Mir.Aggregate (_, vs) -> set_result (union (List.map sources_of vs))
        | Mir.Closure (_, captures) ->
            set_result (union (List.map sources_of captures))
        | Mir.Load_ptr v -> (
            match instr.Mir.iresult with
            | Some result when Mir.has_ref_ty_in decls result.Mir.vty ->
                set_result (sources_of v)
            | _ -> ())
        | Mir.Extract (v, _)
        | Mir.Convert (v, _)
        | Mir.Make_optional (Some v)
        | Mir.Make_error_union (v, _)
        | Mir.Unwrap_error v
        | Mir.Unwrap_optional v
        | Mir.Make_slice (v, _, _)
        | Mir.Field_addr (v, _)
        | Mir.Index_addr (v, _) ->
            set_result (sources_of v)
        | _ -> ())
      instrs
  done;
  let fn_refs = fn_refs_of fn in
  let escaping = ref [] in
  List.iter
    (fun (instr : Mir.instr) ->
      match instr.Mir.idesc with
      | Mir.Call (callee, args, _) ->
          let known =
            match List.assoc_opt callee.Mir.vid fn_refs with
            | Some path -> lookup_summary unknown_summaries path
            | None -> None
          in
          List.iteri
            (fun i arg ->
              if Mir.has_ref_ty_in decls arg.Mir.vty then
                match known with
                | Some idxs ->
                    if List.mem i idxs then
                      escaping := union [ !escaping; sources_of arg ]
                | None -> escaping := union [ !escaping; sources_of arg ])
            args
      | _ -> ())
    instrs;
  !escaping
