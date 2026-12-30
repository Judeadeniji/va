open Driver_lsp_json

(* Code actions facade: quick fixes, refactors, and source.fixAll,
   filtered by the kinds the client asked for. Format and organize
   imports stay with the server loop, which owns the formatter. *)

let wanted only kind =
  only = []
  || List.exists
       (fun prefix ->
         kind = prefix || String.starts_with ~prefix:(prefix ^ ".") kind)
       only

let code_actions ~cache ~roots ~documents ~uri target text ~range ~only =
  let quick =
    if wanted only "quickfix" then
      Driver_lsp_actions_quick.quick_fixes ~cache ~roots ~documents ~uri target
        text ~range
    else []
  in
  let refactor =
    if wanted only "refactor" then
      Driver_lsp_actions_refactor.refactor_actions ~cache ~roots ~documents ~uri
        target text ~range
    else []
  in
  let fix_all =
    if wanted only "source.fixAll" then
      Driver_lsp_actions_quick.fix_all ~cache ~roots ~documents ~uri target text
    else []
  in
  quick @ refactor @ fix_all

let dispatch ~cache ~roots ~documents ~uri target text ~range ~only
    ~format_source =
  match Driver_lsp_route.kind_of_uri uri with
  | Driver_lsp_route.Manifest ->
      Driver_lsp_manifest.code_actions ~uri text range
  | Foreign -> []
  | Va ->
      let formatted = format_source text in
      let format_actions =
        if formatted = text || not (wanted only "source.format") then []
        else
          [
            JObj
              [
                ("title", JStr "Format document");
                ("kind", JStr "source.format");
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
                                        Driver_lsp_pos.range_json text 0
                                          (String.length text) );
                                      ("newText", JStr formatted);
                                    ];
                                ] );
                          ] );
                    ] );
              ];
          ]
      in
      let organize_actions =
        if wanted only "source.organizeImports" then
          Driver_lsp_refs.organize_imports uri text
        else []
      in
      code_actions ~cache ~roots ~documents ~uri target text ~range ~only
      @ format_actions @ organize_actions
