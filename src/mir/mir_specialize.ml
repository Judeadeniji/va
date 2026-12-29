open Va_hir

(* Per-value monomorphization of comptime parameters: each distinct
   tuple of compile-time argument values at a call site gets its own
   clone of the callee with the comptime parameter slots initialized
   from constants, and array lengths that depended on a comptime
   parameter substituted. The original function remains for any call
   whose arguments are not literal constants here. *)

let const_texts (fn : Mir.fn) =
  List.concat_map
    (fun (b : Mir.block) ->
      List.filter_map
        (fun (instr : Mir.instr) ->
          match (instr.Mir.idesc, instr.Mir.iresult) with
          | Mir.Const (_, text), Some r -> Some (r.Mir.vid, text)
          | _ -> None)
        b.Mir.binstrs)
    fn.Mir.fblocks

let rec subst_ty n (ty : Hir.ty) : Hir.ty =
  match ty with
  | Hir.Ty_array (None, elem) -> Hir.Ty_array (Some n, subst_ty n elem)
  | Hir.Ty_array (Some m, elem) -> Hir.Ty_array (Some m, subst_ty n elem)
  | Hir.Ty_vec (elem, lanes) -> Hir.Ty_vec (subst_ty n elem, lanes)
  | Hir.Ty_slice (elem, c) -> Hir.Ty_slice (subst_ty n elem, c)
  | Hir.Ty_optional t -> Hir.Ty_optional (subst_ty n t)
  | Hir.Ty_pointer t -> Hir.Ty_pointer (subst_ty n t)
  | Hir.Ty_many_pointer t -> Hir.Ty_many_pointer (subst_ty n t)
  | Hir.Ty_tuple ts -> Hir.Ty_tuple (List.map (subst_ty n) ts)
  | Hir.Ty_record fields ->
      Hir.Ty_record (List.map (fun (a, t, v) -> (a, subst_ty n t, v)) fields)
  | Hir.Ty_union ts -> Hir.Ty_union (List.map (subst_ty n) ts)
  | Hir.Ty_error_union (t, es) -> Hir.Ty_error_union (subst_ty n t, es)
  | Hir.Ty_join_handle t -> Hir.Ty_join_handle (subst_ty n t)
  | Hir.Ty_range t -> Hir.Ty_range (subst_ty n t)
  | Hir.Ty_fn f ->
      Hir.Ty_fn
        {
          f with
          Hir.params =
            List.map (fun (a, t, r) -> (a, subst_ty n t, r)) f.Hir.params;
          ret = subst_ty n f.Hir.ret;
        }
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
  | Hir.Ty_type | Hir.Ty_invalid ->
      ty

let clone_fn (fn : Mir.fn) values =
  let suffix =
    String.concat "_"
      (List.map
         (fun text ->
           String.map
             (fun c ->
               if
                 (c >= 'a' && c <= 'z')
                 || (c >= 'A' && c <= 'Z')
                 || (c >= '0' && c <= '9')
               then c
               else '_')
             text)
         values)
  in
  let name = fn.Mir.fname ^ "$ct" ^ suffix in
  let array_len =
    match values with
    | first :: _ -> (
        match int_of_string_opt (String.trim first) with
        | Some n when n >= 0 -> n
        | _ -> 0)
    | [] -> 0
  in
  let subst_value (v : Mir.value) =
    { v with Mir.vty = subst_ty array_len v.Mir.vty }
  in
  let comptime_stores =
    List.map2
      (fun idx text ->
        let param = List.nth fn.Mir.fparams idx in
        (param.Mir.vid, text, param))
      fn.Mir.fcomptime values
  in
  let next_vid =
    ref
      (1
      + List.fold_left
          (fun acc (b : Mir.block) ->
            List.fold_left
              (fun acc (instr : Mir.instr) ->
                match instr.Mir.iresult with
                | Some r -> max acc r.Mir.vid
                | None -> acc)
              acc b.Mir.binstrs)
          0 fn.Mir.fblocks)
  in
  let blocks =
    List.map
      (fun (b : Mir.block) ->
        let instrs =
          List.concat_map
            (fun (instr : Mir.instr) ->
              match instr.Mir.idesc with
              | Mir.Store (slot, v)
                when List.exists
                       (fun (vid, _, _) -> vid = v.Mir.vid)
                       comptime_stores ->
                  let _, text, param =
                    List.find
                      (fun (vid, _, _) -> vid = v.Mir.vid)
                      comptime_stores
                  in
                  let const_value =
                    {
                      Mir.vid = !next_vid;
                      vname = "comptime";
                      vty = param.Mir.vty;
                      vspan = instr.Mir.ispan;
                      vprov = Mir.Prov_static;
                    }
                  in
                  incr next_vid;
                  [
                    {
                      Mir.iresult = Some const_value;
                      idesc = Mir.Const (Hir.Lit_int, text);
                      ispan = instr.Mir.ispan;
                      iunwind = None;
                    };
                    {
                      instr with
                      Mir.idesc =
                        Mir.Store
                          ( {
                              slot with
                              Mir.sty = subst_ty array_len slot.Mir.sty;
                            },
                            const_value );
                    };
                  ]
              | _ ->
                  let subst_slot (slot : Mir.slot) =
                    { slot with Mir.sty = subst_ty array_len slot.Mir.sty }
                  in
                  let idesc =
                    match instr.Mir.idesc with
                    | Mir.Alloca slot -> Mir.Alloca (subst_slot slot)
                    | Mir.Load slot -> Mir.Load (subst_slot slot)
                    | Mir.Store (slot, v) ->
                        Mir.Store (subst_slot slot, subst_value v)
                    | Mir.Addr_of slot -> Mir.Addr_of (subst_slot slot)
                    | other -> other
                  in
                  [
                    {
                      instr with
                      Mir.idesc;
                      iresult = Option.map subst_value instr.Mir.iresult;
                    };
                  ])
            b.Mir.binstrs
        in
        {
          b with
          Mir.bparams = List.map subst_value b.Mir.bparams;
          binstrs = instrs;
        })
      fn.Mir.fblocks
  in
  ( name,
    {
      fn with
      Mir.fname = name;
      fparams = List.map subst_value fn.Mir.fparams;
      fret = subst_ty array_len fn.Mir.fret;
      fslots =
        List.map
          (fun (s : Mir.slot) ->
            { s with Mir.sty = subst_ty array_len s.Mir.sty })
          fn.Mir.fslots;
      fblocks = blocks;
      fcomptime = [];
    } )

let specialize (m : Mir.module_) : Mir.module_ =
  let by_name =
    List.filter_map
      (fun (fn : Mir.fn) ->
        if fn.Mir.fcomptime = [] then None else Some (fn.Mir.fname, fn))
      m.Mir.mfns
  in
  if by_name = [] then m
  else
    let clones = ref [] in
    let call_counts = ref [] in
    let specialized_counts = ref [] in
    let bump table name =
      let cur = Option.value (List.assoc_opt name !table) ~default:0 in
      table := (name, cur + 1) :: List.remove_assoc name !table
    in
    let rewrite_fn (fn : Mir.fn) =
      let consts = const_texts fn in
      let fn_refs =
        List.concat_map
          (fun (b : Mir.block) ->
            List.filter_map
              (fun (instr : Mir.instr) ->
                match (instr.Mir.idesc, instr.Mir.iresult) with
                | (Mir.Fn_ref path | Mir.Fn_value path), Some r ->
                    Some (r.Mir.vid, String.concat "." path)
                | _ -> None)
              b.Mir.binstrs)
          fn.Mir.fblocks
      in
      (* vid of Fn_ref -> clone name, decided per call site below by
         rewriting the Fn_ref instr that feeds each specialized call.
         A Fn_ref may feed several calls with different values, so we
         clone the Fn_ref instr per call by pointing the call at a
         fresh value defined just before it. *)
      let next_vid =
        ref
          (1
          + List.fold_left
              (fun acc (b : Mir.block) ->
                List.fold_left
                  (fun acc (instr : Mir.instr) ->
                    match instr.Mir.iresult with
                    | Some r -> max acc r.Mir.vid
                    | None -> acc)
                  acc b.Mir.binstrs)
              0 fn.Mir.fblocks)
      in
      let blocks =
        List.map
          (fun (b : Mir.block) ->
            let instrs =
              List.concat_map
                (fun (instr : Mir.instr) ->
                  match instr.Mir.idesc with
                  | Mir.Call (callee, args, kind) -> (
                      match List.assoc_opt callee.Mir.vid fn_refs with
                      | Some name -> (
                          match List.assoc_opt name by_name with
                          | None -> [ instr ]
                          | Some target ->
                              bump call_counts name;
                              let values =
                                List.map
                                  (fun idx ->
                                    match List.nth_opt args idx with
                                    | Some arg ->
                                        List.assoc_opt arg.Mir.vid consts
                                    | None -> None)
                                  target.Mir.fcomptime
                              in
                              if List.exists Option.is_none values then
                                [ instr ]
                              else
                                let values = List.map Option.get values in
                                let clone_name, clone =
                                  clone_fn target values
                                in
                                bump specialized_counts name;
                                if
                                  not
                                    (List.exists
                                       (fun (n, _) -> n = clone_name)
                                       !clones)
                                then clones := (clone_name, clone) :: !clones;
                                let fresh =
                                  { callee with Mir.vid = !next_vid }
                                in
                                incr next_vid;
                                [
                                  {
                                    Mir.iresult = Some fresh;
                                    idesc = Mir.Fn_ref [ clone_name ];
                                    ispan = instr.Mir.ispan;
                                    iunwind = None;
                                  };
                                  {
                                    instr with
                                    Mir.idesc = Mir.Call (fresh, args, kind);
                                  };
                                ])
                      | None -> [ instr ])
                  | _ -> [ instr ])
                b.Mir.binstrs
            in
            { b with Mir.binstrs = instrs })
          fn.Mir.fblocks
      in
      { fn with Mir.fblocks = blocks }
    in
    let fns = List.map rewrite_fn m.Mir.mfns in
    (* Drop the unspecialized original when every call site was
       specialized; it may contain types that only make sense after
       substitution (array lengths from a comptime parameter). *)
    let fns =
      List.filter
        (fun (fn : Mir.fn) ->
          match List.assoc_opt fn.Mir.fname by_name with
          | None -> true
          | Some _ ->
              let calls =
                Option.value
                  (List.assoc_opt fn.Mir.fname !call_counts)
                  ~default:0
              in
              let specialized =
                Option.value
                  (List.assoc_opt fn.Mir.fname !specialized_counts)
                  ~default:0
              in
              not (calls > 0 && calls = specialized))
        fns
    in
    { m with Mir.mfns = fns @ List.map snd (List.rev !clones) }
