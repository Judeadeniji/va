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

(* Unnecessary greys the span out: unused declarations, dead stores,
   redundant casts, unreachable code and arms, self-assignments.
   Deprecated strikes it through: deprecated declarations and the
   legacy method form. *)
let tags_of_code = function
  | "W0001" | "W0004" | "W0008" | "W0009" | "W0012" | "W0013" | "W0014"
  | "W0015" | "W0016" | "W0018" | "W0019" | "W0020" | "W0023" | "W0024"
  | "W0025" | "W0503" | "E0503" ->
      [ 1 ]
  | "W0002" | "W0003" -> [ 2 ]
  | _ -> []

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

(* Lint levels from the nearest va.toml, live: an unsaved manifest
   buffer wins over disk, so editing [lint] re-levels diagnostics
   before the file is saved. A manifest that does not parse falls
   back to defaults here; its own diagnostics say why. [buffers]
   maps normalized paths to text. *)
let lint_levels_for ~normalize_path ~buffers file =
  let or_default = function
    | Ok levels -> levels
    | Error _ -> Driver_lint_config.default
  in
  match Driver_package_model.nearest_manifest file with
  | None -> Driver_lint_config.default
  | Some manifest_path -> (
      match List.assoc_opt (normalize_path manifest_path) buffers with
      | Some text -> or_default (Driver_lint_config.of_manifest_text text)
      | None -> or_default (Driver_lint_config.for_file file))

(* Cache-key suffix for the root module. Lint levels are part of
   the root result: editing va.toml must not serve diagnostics
   leveled by the old config. *)
let root_cache_suffix ~include_tests ~lint_levels =
  "\x00root"
  ^ (if include_tests then "\x00tests" else "")
  ^ "\x00lint:"
  ^ Driver_lint_config.fingerprint lint_levels

let dedupe_and_level lint_levels diags =
  Driver_diag.apply_lint_levels lint_levels (dedupe_diags diags)
