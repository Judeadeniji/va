open Va_base
open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve

(* Rename and reference targets, occurrence search across open documents,
   and the organize-imports code action. *)

type target_info = {
  word : string;
  word_span : int * int;
  decl : decl option;
  local_bounds : (int * int) option;
  definition_only : bool;
}

let target_at ?(roots = []) ~documents ~target uri text offset =
  match Driver_lsp_pos.word_at text offset with
  | None -> None
  | Some (word, start, stop) ->
      let resolved =
        Driver_lsp_at.resolve_at_detailed ~roots ~documents ~uri target text
          offset
      in
      let decl = Option.map (fun r -> r.Driver_lsp_at.decl) resolved in
      let definition_only =
        match resolved with
        | Some r -> r.Driver_lsp_at.definition_only
        | None -> false
      in
      let local_bounds =
        match decl with
        | Some d
          when d.duri = uri
               &&
               match d.dkind with
               | KParam -> true
               | KVar | KConst ->
                   (* A local binding, not a top-level one: its
                         enclosing item bounds the search. *)
                   not
                     (List.exists
                        (fun top ->
                          top.dname = d.dname
                          && top.dspan.Span.start_off = d.dspan.Span.start_off)
                        (declarations ~uri target text))
               | _ -> false ->
            Some (d.dfull.Span.start_off, d.dfull.end_off)
        | _ -> None
      in
      Some
        { word; word_span = (start, stop); decl; local_bounds; definition_only }

(* Occurrences of the target across the defining file and every open
   document that imports it. Importers reach the name only in qualified
   form, under whatever alias they chose. A local target stays inside
   its enclosing item in its own file. *)
let occurrences_of ?(roots = []) ~documents ~target uri text info =
  let in_bounds (start, _) =
    match info.local_bounds with
    | Some (lo, hi) -> start >= lo && start < hi
    | None -> true
  in
  match info.decl with
  | Some decl when decl.dkind = KField || decl.dkind = KVariant ->
      (* Fields and variants are reached after a dot, plus the
         declaration itself. Record literal field names are not
         renamed; that limit is reported to the user. *)
      let own =
        Driver_lsp_scan.occurrences target text info.word
        |> List.filter (fun (start, _) ->
            start = decl.dspan.Span.start_off
            || (start >= 1 && text.[start - 1] = '.'))
        |> List.map (fun span -> (uri, text, span))
      in
      own
  | Some decl when decl.duri <> uri || decl.dkind <> KModule ->
      let defining_uri = decl.duri in
      let defining =
        match text_of_uri ~documents defining_uri with
        | Some defining_text ->
            Driver_lsp_scan.bare_occurrences target defining_text info.word
            |> List.map (fun span -> (defining_uri, defining_text, span))
        | None -> []
      in
      let defining_path = path_of_uri defining_uri in
      let importers =
        documents
        |> List.filter (fun (doc_uri, _) -> doc_uri <> defining_uri)
        |> List.concat_map (fun (doc_uri, doc_text) ->
            import_bindings target doc_text
            |> List.concat_map (fun (alias, literal, _) ->
                let resolves_here =
                  match module_text ~roots ~documents ~uri:doc_uri literal with
                  | Some (dep_uri, _) -> path_of_uri dep_uri = defining_path
                  | None -> false
                in
                if resolves_here then
                  Driver_lsp_scan.qualified_occurrences target doc_text ~alias
                    info.word
                  |> List.map (fun span -> (doc_uri, doc_text, span))
                else []))
      in
      (* The cursor file itself may be an importer that is not in the
         open set under this uri spelling; its qualified occurrences are
         already covered when it is open. *)
      defining @ importers
  | _ -> (
      Driver_lsp_scan.bare_occurrences target text info.word
      |> List.filter in_bounds
      |> List.map (fun span -> (uri, text, span))
      |> fun own ->
      (* Top-level declaration in this file: open importers use it in
         qualified form. *)
      match info.decl with
      | Some decl when decl.duri = uri && info.local_bounds = None ->
          let defining_path = path_of_uri uri in
          let importers =
            documents
            |> List.filter (fun (doc_uri, _) -> doc_uri <> uri)
            |> List.concat_map (fun (doc_uri, doc_text) ->
                import_bindings target doc_text
                |> List.concat_map (fun (alias, literal, _) ->
                    let resolves_here =
                      match
                        module_text ~roots ~documents ~uri:doc_uri literal
                      with
                      | Some (dep_uri, _) -> path_of_uri dep_uri = defining_path
                      | None -> false
                    in
                    if resolves_here then
                      Driver_lsp_scan.qualified_occurrences target doc_text
                        ~alias info.word
                      |> List.map (fun span -> (doc_uri, doc_text, span))
                    else []))
          in
          own @ importers
      | _ -> own)

let renameable info =
  match info.decl with
  | None -> false
  | Some decl ->
      (not info.definition_only) && (not decl.dsynthetic)
      && decl.dspan <> Span.dummy
      && Driver_modules.stdlib_identity_of_path (path_of_uri decl.duri) = None
      (* A standard library file found through a workspace root is
         still standard library, even when the compiler's own search
         cannot see the tree to say so. *)
      &&
      let parts = String.split_on_char '/' (path_of_uri decl.duri) in
      let rec has_stdlib_package = function
        | "stdlib" :: pkg :: _ -> List.mem pkg Driver_modules.stdlib_names
        | _ :: rest -> has_stdlib_package rest
        | [] -> false
      in
      not (has_stdlib_package parts)

let organize_imports uri text =
  (* Sort and dedupe each contiguous block of import binding lines.
     Only lines that are exactly an import binding take part, so the
     edit cannot disturb anything else. *)
  let lines = String.split_on_char '\n' text in
  let import_line line =
    let trimmed = String.trim line in
    let starts =
      String.starts_with ~prefix:"const " trimmed
      || String.starts_with ~prefix:"pub const " trimmed
    in
    starts
    &&
    let rec find i =
      i + 8 <= String.length trimmed
      && (String.sub trimmed i 8 = "@import(" || find (i + 1))
    in
    find 0
  in
  let rec blocks idx run acc = function
    | [] ->
        if run <> [] then (idx - List.length run, List.rev run) :: acc else acc
    | line :: rest ->
        if import_line line then blocks (idx + 1) (line :: run) acc rest
        else
          blocks (idx + 1) []
            (if run <> [] then (idx - List.length run, List.rev run) :: acc
             else acc)
            rest
  in
  blocks 0 [] [] lines
  |> List.filter_map (fun (first_line, block) ->
      if List.length block < 2 then None
      else
        let import_path line =
          match (String.index_opt line '"', String.rindex_opt line '"') with
          | Some first, Some last when last > first ->
              String.sub line (first + 1) (last - first - 1)
          | _ -> String.trim line
        in
        let sorted =
          block
          |> List.sort (fun a b ->
              match compare (import_path a) (import_path b) with
              | 0 -> compare (String.trim a) (String.trim b)
              | order -> order)
          |> List.fold_left
               (fun acc line ->
                 match acc with
                 | prev :: _ when String.trim prev = String.trim line -> acc
                 | _ -> line :: acc)
               []
          |> List.rev
        in
        if sorted = block then None
        else
          let start_off =
            lines
            |> List.filteri (fun i _ -> i < first_line)
            |> List.fold_left (fun acc l -> acc + String.length l + 1) 0
          in
          let end_off =
            start_off
            + List.fold_left (fun acc l -> acc + String.length l + 1) 0 block
            - 1
          in
          Some
            (JObj
               [
                 ("title", JStr "Organize imports");
                 ("kind", JStr "source.organizeImports");
                 ( "edit",
                   JObj
                     [
                       ( "changes",
                         JObj
                           [
                             ( uri,
                               JArr
                                 [
                                   JObj
                                     [
                                       ( "range",
                                         Driver_lsp_pos.range_json text
                                           start_off end_off );
                                       ( "newText",
                                         JStr (String.concat "\n" sorted) );
                                     ];
                                 ] );
                           ] );
                     ] );
               ]))
