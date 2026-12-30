open Va_base

let dedupe_diags diags =
  let seen = Hashtbl.create 256 in
  List.filter
    (fun (d : Diagnostic.t) ->
      let key =
        ( d.span.Span.start_off,
          d.span.Span.end_off,
          d.code,
          d.message,
          d.severity )
      in
      if Hashtbl.mem seen key then false
      else (
        Hashtbl.replace seen key ();
        true))
    diags
  |> List.sort (fun (a : Diagnostic.t) (b : Diagnostic.t) ->
      compare
        (a.span.Span.start_off, a.code, a.message)
        (b.span.Span.start_off, b.code, b.message))

let dedupe_entries key_of entries =
  let seen = ref [] in
  List.filter
    (fun entry ->
      let key = key_of entry in
      if List.mem key !seen then false
      else (
        seen := key :: !seen;
        true))
    entries

(* Imported type declarations join the importing module so MIR
   lowering sees struct and enum layouts, exactly as in
   [Driver.load_hir]. Transitive declarations arrive already
   qualified inside each dependency. *)
let merge_dep_decls direct_deps hir =
  (* direct_deps: (canonical, hir) pairs *)
  let dep_decls =
    Driver_merge.dedup_by
      (fun (item : Va_hir.Hir.item) ->
        match item.Va_hir.Hir.idesc with
        | Va_hir.Hir.Item_struct { sname; _ } -> sname
        | Va_hir.Hir.Item_enum { ename; _ } -> ename
        | Va_hir.Hir.Item_type_alias { tname; _ } -> tname
        | _ -> "")
      (List.concat_map
         (fun (canonical, dep_hir) ->
           let type_names =
             List.filter_map
               (fun (m : Va_hir.Hir.member) ->
                 match m.Va_hir.Hir.mem_kind with
                 | Va_hir.Hir.Member_struct _ | Va_hir.Hir.Member_enum _
                 | Va_hir.Hir.Member_alias ->
                     Some m.Va_hir.Hir.mem_name
                 | Va_hir.Hir.Member_fn | Va_hir.Hir.Member_binding _
                 | Va_hir.Hir.Member_template _ | Va_hir.Hir.Member_reexport _
                   ->
                     None)
               dep_hir.Va_hir.Hir.mexports
           in
           List.filter_map
             (fun (item : Va_hir.Hir.item) ->
               match item.Va_hir.Hir.idesc with
               | Va_hir.Hir.Item_struct _ | Va_hir.Hir.Item_enum _
               | Va_hir.Hir.Item_type_alias _ ->
                   Some
                     (Driver_merge.qualify_decl_item canonical type_names item)
               | _ -> None)
             dep_hir.Va_hir.Hir.mitems)
         direct_deps)
  in
  { hir with Va_hir.Hir.mitems = dep_decls @ hir.Va_hir.Hir.mitems }
