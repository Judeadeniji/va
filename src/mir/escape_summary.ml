module IntMap = Map.Make (Int)
module IntSet = Set.Make (Int)
module StringMap = Map.Make (String)

(* Interprocedural provenance summaries for escape checking.

   Four summaries per function, computed together to a fixpoint
   because they depend on each other: which parameters may flow
   into the return value, which (source, destination) parameter
   pairs describe a store through a destination parameter, which
   parameters may be stored into a module global, and which
   parameters may be forwarded to a callee the compiler cannot
   prove borrow-only.

   Source sets are symbolic parameter indices. A value stored
   through a pointer or slice that originates in a local slot
   taints that slot, so a container or heap object built in a
   helper and returned carries the stored value's sources into
   the helper's return summary. Allocation helpers need no
   special case: their summaries fall out of the same propagation
   (the allocator parameter flows into the result, and an
   initializing value flows only when the element type can carry
   a reference, because the store that would taint the result
   only forms an out-pair for reference-carrying values). *)

type 'a summaries = { exact : 'a StringMap.t; by_last : 'a StringMap.t }

let last_segment key =
  match List.rev (String.split_on_char '.' key) with x :: _ -> x | [] -> key

(* Keys are full function names, including the [$hash$type] suffix
   of a generic instantiation: stripping it made every [List]
   method share one summary and let a user function named [dupe]
   inherit the [mem] summary. Lookup tries the exact qualified
   name, then the last segment; entries that collide on the last
   segment merge conservatively instead of first-wins. *)
let summaries_of_list merge entries =
  List.fold_left
    (fun acc (key, value) ->
      let add map k =
        match StringMap.find_opt k map with
        | Some old -> StringMap.add k (merge old value) map
        | None -> StringMap.add k value map
      in
      {
        exact = add acc.exact key;
        by_last = add acc.by_last (last_segment key);
      })
    { exact = StringMap.empty; by_last = StringMap.empty }
    entries

let lookup_summary summaries path =
  match StringMap.find_opt (String.concat "." path) summaries.exact with
  | Some _ as found -> found
  | None -> (
      let last = match List.rev path with x :: _ -> x | [] -> "" in
      match StringMap.find_opt last summaries.exact with
      | Some _ as found -> found
      | None -> StringMap.find_opt last summaries.by_last)

let union lists = List.sort_uniq compare (List.concat lists)

type tables = {
  ret : int list summaries;
  out : (int * int) list summaries;
  global : int list summaries;
  unknown : int list summaries;
}

type fn_summaries = {
  fn_ret : int list;
  fn_out : (int * int) list;
  fn_global : int list;
  fn_unknown : int list;
}

let fn_refs_of (fn : Mir.fn) =
  List.fold_left
    (fun acc block ->
      List.fold_left
        (fun acc instr ->
          match (instr.Mir.idesc, instr.Mir.iresult) with
          | (Mir.Fn_ref path | Mir.Fn_value path), Some result ->
              IntMap.add result.Mir.vid path acc
          | _ -> acc)
        acc block.Mir.binstrs)
    IntMap.empty fn.Mir.fblocks

(* Propagation over one function body, given the current summary
   tables for callees. Returns the four summaries for this
   function. *)
let summaries_of decls tables (fn : Mir.fn) =
  let value_sources =
    ref
      (List.fold_left
         (fun acc (i, (p : Mir.value)) -> IntMap.add p.Mir.vid [ i ] acc)
         IntMap.empty
         (List.mapi (fun i p -> (i, p)) fn.Mir.fparams))
  in
  let slot_sources = ref IntMap.empty in
  (* Identity sources: parameters the storage itself derives from,
     unaffected by content taint. Out-pair destinations are named
     by identity, not by what the destination currently contains:
     after [map.put] stores a value, the map slot contains the
     value parameter, but the destination parameter is still only
     [self]. *)
  let value_identity =
    ref
      (List.fold_left
         (fun acc (i, (p : Mir.value)) -> IntMap.add p.Mir.vid [ i ] acc)
         IntMap.empty
         (List.mapi (fun i p -> (i, p)) fn.Mir.fparams))
  in
  let slot_identity = ref IntMap.empty in
  let origin_slots = ref IntMap.empty in
  let slot_alias = ref IntMap.empty in
  let global_addrs = ref IntSet.empty in
  let fn_refs = fn_refs_of fn in
  let sources_of (v : Mir.value) =
    Option.value (IntMap.find_opt v.Mir.vid !value_sources) ~default:[]
  in
  let origins_of (v : Mir.value) =
    Option.value (IntMap.find_opt v.Mir.vid !origin_slots) ~default:[]
  in
  let identity_of (v : Mir.value) =
    Option.value (IntMap.find_opt v.Mir.vid !value_identity) ~default:[]
  in
  let alias_group sid =
    Option.value (IntMap.find_opt sid !slot_alias) ~default:[ sid ]
  in
  let sources_with_origins v =
    union
      (sources_of v
      :: List.map
           (fun sid ->
             Option.value (IntMap.find_opt sid !slot_sources) ~default:[])
           (origins_of v))
  in
  let changed = ref false in
  let grow map key values =
    let old = Option.value (IntMap.find_opt key !map) ~default:[] in
    let merged = union [ old; values ] in
    if merged <> old then (
      changed := true;
      map := IntMap.add key merged !map)
  in
  let taint_origins origins sources =
    List.iter
      (fun sid ->
        List.iter
          (fun member -> grow slot_sources member sources)
          (alias_group sid))
      origins
  in
  let set_result instr sources identity origins =
    match instr.Mir.iresult with
    | Some result ->
        grow value_sources result.Mir.vid sources;
        grow value_identity result.Mir.vid identity;
        grow origin_slots result.Mir.vid origins
    | None -> ()
  in
  (* Only a direct fn_ref names a callee whose summary may be
     used. A function value called indirectly has no summary:
     looking it up by value name matched unrelated functions that
     happen to share the name. *)
  let call_path callee = IntMap.find_opt callee.Mir.vid fn_refs in
  let lookup table callee =
    match call_path callee with
    | Some path -> lookup_summary table path
    | None -> None
  in
  let instrs =
    List.concat_map (fun (b : Mir.block) -> b.Mir.binstrs) fn.Mir.fblocks
  in
  let blocks_by_id =
    List.fold_left
      (fun acc (b : Mir.block) -> IntMap.add b.Mir.bid b acc)
      IntMap.empty fn.Mir.fblocks
  in
  let mark_global instr =
    match instr.Mir.iresult with
    | Some result ->
        if not (IntSet.mem result.Mir.vid !global_addrs) then (
          changed := true;
          global_addrs := IntSet.add result.Mir.vid !global_addrs)
    | None -> ()
  in
  let transfer instr =
    match instr.Mir.idesc with
    | Mir.Store (slot, v) ->
        grow slot_sources slot.Mir.sid (sources_of v);
        grow slot_identity slot.Mir.sid (identity_of v);
        let group =
          union ([ slot.Mir.sid ] :: List.map alias_group (origins_of v))
        in
        List.iter
          (fun member ->
            let old =
              Option.value (IntMap.find_opt member !slot_alias) ~default:[]
            in
            let merged = union [ old; group ] in
            if merged <> old then (
              changed := true;
              slot_alias := IntMap.add member merged !slot_alias))
          group
    | Mir.Store_ptr (addr, v) ->
        if Mir.has_ref_ty_in decls v.Mir.vty then
          taint_origins (origins_of addr) (sources_of v)
    | Mir.Load slot ->
        set_result instr
          (Option.value
             (IntMap.find_opt slot.Mir.sid !slot_sources)
             ~default:[])
          (Option.value
             (IntMap.find_opt slot.Mir.sid !slot_identity)
             ~default:[])
          [ slot.Mir.sid ]
    | Mir.Addr_of slot ->
        set_result instr []
          (Option.value
             (IntMap.find_opt slot.Mir.sid !slot_identity)
             ~default:[])
          [ slot.Mir.sid ]
    | Mir.Global_ref _ -> mark_global instr
    | Mir.Call (callee, args, _) -> (
        List.iter
          (fun v ->
            if Mir.has_fn_ty_in decls v.Mir.vty then
              taint_origins (origins_of v) (sources_of v))
          (callee :: args);
        (match lookup tables.out callee with
        | Some pairs ->
            List.iter
              (fun (src_i, out_i) ->
                match (List.nth_opt args src_i, List.nth_opt args out_i) with
                | Some src, Some out ->
                    taint_origins (origins_of out) (sources_of src)
                | _ -> ())
              pairs
        | None -> ());
        match instr.Mir.iresult with
        | Some result when Mir.has_ref_ty_in decls result.Mir.vty -> (
            match lookup tables.ret callee with
            | Some sources ->
                let flowing =
                  List.filter_map
                    (fun (i, arg) ->
                      if List.mem i sources then Some arg else None)
                    (List.mapi (fun i arg -> (i, arg)) args)
                in
                set_result instr
                  (union (List.map sources_of flowing))
                  (union (List.map identity_of flowing))
                  (union (List.map origins_of flowing))
            | None ->
                set_result instr
                  (union (List.map sources_of args))
                  (union (List.map identity_of args))
                  (union (List.map origins_of args)))
        | _ -> ())
    | Mir.Aggregate (_, vs) | Mir.Closure (_, vs) ->
        set_result instr
          (union (List.map sources_of vs))
          (union (List.map identity_of vs))
          (union (List.map origins_of vs))
    | Mir.Load_ptr v -> (
        match instr.Mir.iresult with
        | Some result when Mir.has_ref_ty_in decls result.Mir.vty ->
            set_result instr (sources_of v) (identity_of v) (origins_of v)
        | _ -> ())
    | Mir.Extract (v, _)
    | Mir.Convert (v, _)
    | Mir.Make_optional (Some v)
    | Mir.Make_error_union (v, _)
    | Mir.Unwrap_error v
    | Mir.Unwrap_optional v
    | Mir.Make_slice (v, _, _)
    | Mir.Field_addr (v, _)
    | Mir.Index_addr (v, _) -> (
        set_result instr (sources_of v) (identity_of v) (origins_of v);
        match instr.Mir.idesc with
        | (Mir.Field_addr _ | Mir.Index_addr _)
          when IntSet.mem v.Mir.vid !global_addrs ->
            mark_global instr
        | _ -> ())
    | Mir.Intrinsic (_, _, _, vs) -> (
        match instr.Mir.iresult with
        | Some result when Mir.has_ref_ty_in decls result.Mir.vty ->
            set_result instr
              (union (List.map sources_of vs))
              (union (List.map identity_of vs))
              (union (List.map origins_of vs))
        | _ -> ())
    | Mir.Binary (_, a, b, _) -> (
        match instr.Mir.iresult with
        | Some result when Mir.has_ref_ty_in decls result.Mir.vty ->
            set_result instr
              (union [ sources_of a; sources_of b ])
              (union [ identity_of a; identity_of b ])
              (union [ origins_of a; origins_of b ])
        | _ -> ())
    | Mir.Unary (_, v) -> (
        match instr.Mir.iresult with
        | Some result when Mir.has_ref_ty_in decls result.Mir.vty ->
            set_result instr (sources_of v) (identity_of v) (origins_of v)
        | _ -> ())
    | Mir.Const _ | Mir.Null | Mir.Zero _ | Mir.Alloca _ | Mir.Fn_ref _
    | Mir.Fn_value _
    | Mir.Make_optional None
    | Mir.Is_error _ | Mir.Is_null _ | Mir.Slice_len _ | Mir.Bounds_check _
    | Mir.Utf8_boundary_check _ | Mir.Make_range _ | Mir.Asm _
    | Mir.Discriminant _ | Mir.Defer_mark _ ->
        ()
  in
  let rec iterate rounds =
    if rounds <= 0 then ()
    else (
      changed := false;
      List.iter transfer instrs;
      List.iter
        (fun (block : Mir.block) ->
          let edges =
            match block.Mir.bterm.Mir.tdesc with
            | Mir.Jump (bid, args) -> [ (bid, args) ]
            | Mir.Branch (_, t, targs, e, eargs, _) ->
                [ (t, targs); (e, eargs) ]
            | Mir.Switch _ | Mir.Return _ | Mir.Trap _ | Mir.Resume_panic -> []
          in
          List.iter
            (fun (bid, args) ->
              match IntMap.find_opt bid blocks_by_id with
              | Some succ when List.length args = List.length succ.Mir.bparams
                ->
                  List.iter2
                    (fun arg param ->
                      grow value_sources param.Mir.vid (sources_of arg);
                      grow value_identity param.Mir.vid (identity_of arg);
                      grow origin_slots param.Mir.vid (origins_of arg))
                    args succ.Mir.bparams
              | _ -> ())
            edges)
        fn.Mir.fblocks;
      if !changed then iterate (rounds - 1))
  in
  iterate 64;
  let fn_ret =
    union
      (List.filter_map
         (fun (block : Mir.block) ->
           match block.Mir.bterm.Mir.tdesc with
           | Mir.Return (Some v) when Mir.has_ref_ty_in decls v.Mir.vty ->
               Some (sources_with_origins v)
           | _ -> None)
         fn.Mir.fblocks)
  in
  let fn_out =
    let pairs = ref [] in
    let add_pairs srcs outs =
      List.iter
        (fun out_i ->
          List.iter
            (fun src_i ->
              if src_i <> out_i then pairs := (src_i, out_i) :: !pairs)
            srcs)
        outs
    in
    (* [mem.copy] copies bytes, so no element store forms a pair
       in its body. When the element type can carry a reference,
       the destination nevertheless receives the source elements:
       add the pair by signature, identified by the defining
       module digest in the instantiation name so a user function
       named [copy] is unaffected. *)
    let digest m = String.sub (Digest.to_hex (Digest.string m)) 0 8 in
    (match String.split_on_char '$' (last_segment fn.Mir.fname) with
    | "copy" :: hash :: _
      when hash = digest "mem" || hash = digest "mem/src/allocator.va" -> (
        match fn.Mir.fparams with
        | [ dst; _src ] -> (
            match dst.Mir.vty with
            | Va_hir.Hir.Ty_slice (elem, _) when Mir.has_ref_ty_in decls elem ->
                pairs := (1, 0) :: !pairs
            | _ -> ())
        | _ -> ())
    | _ -> ());
    List.iter
      (fun instr ->
        match instr.Mir.idesc with
        | Mir.Store_ptr (addr, v) when Mir.has_ref_ty_in decls v.Mir.vty ->
            add_pairs (sources_with_origins v) (identity_of addr)
        | Mir.Call (callee, args, _) -> (
            match lookup tables.out callee with
            | Some callee_pairs ->
                List.iter
                  (fun (src_i, out_i) ->
                    match
                      (List.nth_opt args src_i, List.nth_opt args out_i)
                    with
                    | Some src, Some out ->
                        add_pairs (sources_with_origins src) (identity_of out)
                    | _ -> ())
                  callee_pairs
            | None -> ())
        | _ -> ())
      instrs;
    List.sort_uniq compare !pairs
  in
  let fn_global =
    let escaping = ref [] in
    List.iter
      (fun instr ->
        match instr.Mir.idesc with
        | Mir.Store_ptr (addr, v)
          when IntSet.mem addr.Mir.vid !global_addrs
               && Mir.has_ref_ty_in decls v.Mir.vty ->
            escaping := union [ !escaping; sources_with_origins v ]
        | Mir.Call (callee, args, _) -> (
            match lookup tables.global callee with
            | Some idxs ->
                List.iter
                  (fun i ->
                    match List.nth_opt args i with
                    | Some arg ->
                        escaping :=
                          union [ !escaping; sources_with_origins arg ]
                    | None -> ())
                  idxs
            | None -> ())
        | _ -> ())
      instrs;
    !escaping
  in
  let fn_unknown =
    let escaping = ref [] in
    List.iter
      (fun instr ->
        match instr.Mir.idesc with
        | Mir.Call (callee, args, _) ->
            let known =
              match IntMap.find_opt callee.Mir.vid fn_refs with
              | Some path -> lookup_summary tables.unknown path
              | None -> None
            in
            List.iteri
              (fun i arg ->
                if Mir.has_ref_ty_in decls arg.Mir.vty then
                  match known with
                  | Some idxs ->
                      if List.mem i idxs then
                        escaping :=
                          union [ !escaping; sources_with_origins arg ]
                  | None ->
                      escaping := union [ !escaping; sources_with_origins arg ])
              args
        | _ -> ())
      instrs;
    !escaping
  in
  { fn_ret; fn_out; fn_global; fn_unknown }

let tables_of entries =
  {
    ret =
      summaries_of_list
        (fun a b -> union [ a; b ])
        (List.map (fun (name, s) -> (name, s.fn_ret)) entries);
    out =
      summaries_of_list
        (fun a b -> List.sort_uniq compare (a @ b))
        (List.map (fun (name, s) -> (name, s.fn_out)) entries);
    global =
      summaries_of_list
        (fun a b -> union [ a; b ])
        (List.map (fun (name, s) -> (name, s.fn_global)) entries);
    unknown =
      summaries_of_list
        (fun a b -> union [ a; b ])
        (List.map (fun (name, s) -> (name, s.fn_unknown)) entries);
  }

(* Iterate to a fixpoint: summaries only grow, so this terminates.
   A fixed round cap silently under-approximated deep call chains.
   The generous cap is a widening guard, not an approximation: if
   it is ever hit, every parameter is treated as escaping. *)
let compute decls fns =
  let empty = { fn_ret = []; fn_out = []; fn_global = []; fn_unknown = [] } in
  let widened (fn : Mir.fn) =
    let idxs = List.mapi (fun i _ -> i) fn.Mir.fparams in
    {
      fn_ret = idxs;
      fn_out =
        List.concat_map
          (fun src ->
            List.filter_map
              (fun out -> if src <> out then Some (src, out) else None)
              idxs)
          idxs;
      fn_global = idxs;
      fn_unknown = idxs;
    }
  in
  let rec go rounds current =
    let tables = tables_of current in
    let next =
      List.map
        (fun (fn : Mir.fn) -> (fn.Mir.fname, summaries_of decls tables fn))
        fns
    in
    if next = current then tables
    else if rounds <= 0 then
      tables_of (List.map (fun (fn : Mir.fn) -> (fn.Mir.fname, widened fn)) fns)
    else go (rounds - 1) next
  in
  go 128 (List.map (fun (fn : Mir.fn) -> (fn.Mir.fname, empty)) fns)
