open Va_base
open Driver_lsp_json
open Driver_lsp_decls

(* LSP SymbolKind values. *)
let symbol_kind = function
  | KFn -> 12
  | KStruct -> 23
  | KEnum -> 10
  | KType -> 5
  | KConst -> 14
  | KVar -> 13
  | KField -> 8
  | KVariant -> 22
  | KModule -> 2
  | KParam -> 13
  | KTest -> 12

let rec document_symbol index (decl : decl) =
  JObj
    ([
       (* DocumentSymbol.name must be non-empty; VS Code rejects the
          whole response over one falsy name. *)
       ("name", JStr (if decl.dname = "" then "(unnamed)" else decl.dname));
       ("detail", JStr decl.ddetail);
       ("kind", JNum (float_of_int (symbol_kind decl.dkind)));
       ( "range",
         Driver_lsp_pos.range_json_indexed index decl.dfull.Span.start_off
           decl.dfull.end_off );
       ( "selectionRange",
         Driver_lsp_pos.range_json_indexed index decl.dspan.Span.start_off
           decl.dspan.end_off );
     ]
    @
    match decl.dchildren with
    | [] -> []
    | children ->
        [ ("children", JArr (List.map (document_symbol index) children)) ])

let document_symbols ~cache ?(roots = []) ~documents ~uri target text =
  let index = Driver_lsp_pos.line_index_of_text text in
  declarations ~uri target text
  |> Driver_lsp_types.enrich_decls ~cache ~roots ~documents ~target
  |> List.map (document_symbol index)

let contains_ci haystack needle =
  let haystack = String.lowercase_ascii haystack in
  let needle = String.lowercase_ascii needle in
  let n = String.length haystack and m = String.length needle in
  let rec go i =
    i + m <= n && (String.sub haystack i m = needle || go (i + 1))
  in
  m = 0 || go 0

let workspace_symbols ~cache ?(roots = []) ~documents target query =
  let seen = ref [] in
  let collect uri text decls =
    (* Enrich only declarations the query can return, and without
       partial analysis: a workspace-wide request must not pay
       recovery rounds for every broken file it touches. A broken
       file's symbols keep their written detail here; document
       symbols and hover still show recovered types. *)
    decls
    |> List.filter (fun decl ->
        contains_ci decl.dname query
        || List.exists
             (fun child -> contains_ci child.dname query)
             decl.dchildren)
    |> Driver_lsp_types.enrich_decls ~recover:false ~cache ~roots ~documents
         ~target
    |> List.concat_map (fun decl -> decl :: decl.dchildren)
    |> List.filter_map (fun (decl : decl) ->
        let key = (decl.duri, decl.dname, decl.dspan.Span.start_off) in
        if decl.dname = "" || decl.dspan = Span.dummy || List.mem key !seen then
          None
        else if not (contains_ci decl.dname query) then None
        else (
          seen := key :: !seen;
          let decl_text =
            if decl.duri = uri then text
            else
              Option.value
                (Driver_lsp_resolve.text_of_uri ~documents decl.duri)
                ~default:text
          in
          let fields =
            [
              ("name", JStr decl.dname);
              ("kind", JNum (float_of_int (symbol_kind decl.dkind)));
              ("detail", JStr decl.ddetail);
            ]
            @ (match decl.dparent with
              | Some parent -> [ ("containerName", JStr parent) ]
              | None -> [])
            @ [
                ( "location",
                  JObj
                    [
                      ("uri", JStr decl.duri);
                      ( "range",
                        Driver_lsp_pos.range_json decl_text
                          decl.dspan.Span.start_off decl.dspan.end_off );
                    ] );
              ]
          in
          Some (JObj fields)))
  in
  documents
  |> List.concat_map (fun (uri, text) ->
      collect uri text
        (Driver_lsp_resolve.all_declarations ~roots ~documents ~uri target text))
