open Driver_lsp_json
open Driver_lsp_decls
module T = Va_syntax.Token

let signature_help ~cache ?(roots = []) ~documents ~uri target text offset =
  let toks =
    Driver_lsp_scan.tokens target text
    |> List.filter (fun (tok : T.t) -> tok.span.Va_base.Span.end_off <= offset)
  in
  let arr = Array.of_list toks in
  let rec scan i depth commas =
    if i < 0 then None
    else
      match arr.(i).T.kind with
      | T.Punct (T.RParen | T.RBracket | T.RBrace) ->
          scan (i - 1) (depth + 1) commas
      | T.Punct (T.LBracket | T.LBrace) ->
          if depth > 0 then scan (i - 1) (depth - 1) commas
          else scan (i - 1) depth commas
      | T.Punct T.LParen ->
          if depth = 0 then Some (i, commas)
          else scan (i - 1) (depth - 1) commas
      | T.Punct T.Comma when depth = 0 -> scan (i - 1) depth (commas + 1)
      | _ -> scan (i - 1) depth commas
  in
  match scan (Array.length arr - 1) 0 0 with
  | None -> JNull
  | Some (open_idx, commas) -> (
      (* Callee chain immediately before the open paren. *)
      let rec chain i acc =
        if i < 0 then acc
        else
          match arr.(i).T.kind with
          | T.Ident ->
              let acc = arr.(i).lexeme :: acc in
              if i >= 2 && arr.(i - 1).T.kind = T.Punct T.Dot then
                chain (i - 2) acc
              else acc
          | _ -> acc
      in
      let callee = chain (open_idx - 1) [] in
      let intrinsic =
        if open_idx >= 1 then
          match arr.(open_idx - 1).T.kind with
          | T.Intrinsic ->
              let lexeme = arr.(open_idx - 1).T.lexeme in
              let name =
                if String.length lexeme > 0 && lexeme.[0] = '@' then
                  String.sub lexeme 1 (String.length lexeme - 1)
                else lexeme
              in
              Driver_lsp_intrinsics.find name
          | _ -> None
        else None
      in
      match intrinsic with
      | Some intrinsic ->
          let active =
            match intrinsic.params with
            | [] -> 0
            | params -> min commas (List.length params - 1)
          in
          JObj
            [
              ( "signatures",
                JArr
                  [
                    JObj
                      [
                        ("label", JStr intrinsic.signature);
                        ( "parameters",
                          JArr
                            (List.map
                               (fun param -> JObj [ ("label", JStr param) ])
                               intrinsic.params) );
                        ( "documentation",
                          JObj
                            [
                              ("kind", JStr "markdown");
                              ( "value",
                                JStr
                                  (Driver_lsp_intrinsics.hover_markdown
                                     intrinsic) );
                            ] );
                      ];
                  ] );
              ("activeSignature", JNum 0.0);
              ("activeParameter", JNum (float_of_int active));
            ]
      | None -> (
          (* A variant payload constructor is a call like any other:
             [Shape.Circle(radius: 1.0)] resolves through the chain,
             and the shorthand [.Circle(radius: 1.0)] through the
             expected type or the one enum declaring it. *)
          let shorthand_callee =
            match callee with
            | [ word ]
              when open_idx >= 3
                   && arr.(open_idx - 2).T.kind = T.Punct T.Dot
                   &&
                   match arr.(open_idx - 3).T.kind with
                   | T.Ident -> false
                   | _ -> true -> (
                let word_offset =
                  arr.(open_idx - 1).T.span.Va_base.Span.start_off
                in
                let from_expected =
                  Driver_lsp_infer.expected_types_at ~roots ~documents ~uri
                    target text word_offset
                  |> List.concat_map (fun type_decl ->
                      Driver_lsp_resolve.members_of_type ~roots ~documents ~uri
                        target text type_decl)
                  |> List.find_opt (fun member ->
                      (member.dkind = KVariant || member.dkind = KFn)
                      && member.dname = word)
                in
                match from_expected with
                | Some _ as found -> found
                | None ->
                    Driver_lsp_at.shorthand_variant ~roots ~documents ~uri
                      target text ~expected:None word)
            | _ -> None
          in
          let resolved =
            match shorthand_callee with
            | Some _ as found -> found
            | None ->
                Driver_lsp_resolve.resolve_chain ~roots ~at:offset ~documents
                  ~uri target text callee
          in
          match resolved with
          | Some decl when decl.dkind = KFn || decl.dparams <> [] ->
              let decl =
                match
                  Driver_lsp_types.enrich_decls ~cache ~roots ~documents ~target
                    [ decl ]
                with
                | enriched :: _ -> enriched
                | [] -> decl
              in
              (* Named arguments may be written in any order, so the
                 argument the cursor is in names its own parameter:
                 [Shape.Rect(h: 2.0, w: |)] highlights [w]. The
                 comma count is the fallback for positional calls. *)
              let named_active =
                let rec segment_start i depth =
                  if i <= open_idx then open_idx + 1
                  else
                    match arr.(i).T.kind with
                    | T.Punct (T.RParen | T.RBracket | T.RBrace) ->
                        segment_start (i - 1) (depth + 1)
                    | T.Punct (T.LParen | T.LBracket | T.LBrace) ->
                        if depth > 0 then segment_start (i - 1) (depth - 1)
                        else i + 1
                    | T.Punct T.Comma when depth = 0 -> i + 1
                    | _ -> segment_start (i - 1) depth
                in
                let first = segment_start (Array.length arr - 1) 0 in
                if
                  first + 1 < Array.length arr
                  && arr.(first).T.kind = T.Ident
                  && arr.(first + 1).T.kind = T.Punct T.Colon
                then
                  let name = arr.(first).T.lexeme in
                  let param_name param =
                    match String.index_opt param ':' with
                    | Some colon -> String.trim (String.sub param 0 colon)
                    | None -> param
                  in
                  List.find_index
                    (fun param -> param_name param = name)
                    decl.dparams
                else None
              in
              let active =
                match named_active with
                | Some index -> index
                | None -> (
                    match decl.dparams with
                    | [] -> 0
                    | params -> min commas (List.length params - 1))
              in
              JObj
                [
                  ( "signatures",
                    JArr
                      [
                        JObj
                          ([
                             ("label", JStr decl.ddetail);
                             ( "parameters",
                               JArr
                                 (List.map
                                    (fun param ->
                                      JObj [ ("label", JStr param) ])
                                    decl.dparams) );
                           ]
                          @
                          let documentation =
                            match (decl.dnote, decl.ddoc) with
                            | "", doc -> doc
                            | note, "" -> note
                            | note, doc -> note ^ "\n\n" ^ doc
                          in
                          if documentation = "" then []
                          else
                            [
                              ( "documentation",
                                JObj
                                  [
                                    ("kind", JStr "markdown");
                                    ("value", JStr documentation);
                                  ] );
                            ]);
                      ] );
                  ("activeSignature", JNum 0.0);
                  ("activeParameter", JNum (float_of_int active));
                ]
          | _ -> (
              (* The panic family resolves to no declaration; the
                 catalogue answers unless a user declaration with
                 the same name shadowed it above. *)
              match callee with
              | [ name ] -> (
                  match Driver_lsp_builtins.find name with
                  | Some builtin when builtin.params <> [] ->
                      let active =
                        min commas (List.length builtin.params - 1)
                      in
                      JObj
                        [
                          ( "signatures",
                            JArr
                              [
                                JObj
                                  [
                                    ("label", JStr builtin.signature);
                                    ( "parameters",
                                      JArr
                                        (List.map
                                           (fun param ->
                                             JObj [ ("label", JStr param) ])
                                           builtin.params) );
                                    ( "documentation",
                                      JObj
                                        [
                                          ("kind", JStr "markdown");
                                          ( "value",
                                            JStr
                                              (Driver_lsp_builtins
                                               .hover_markdown builtin) );
                                        ] );
                                  ];
                              ] );
                          ("activeSignature", JNum 0.0);
                          ("activeParameter", JNum (float_of_int active));
                        ]
                  | _ -> JNull)
              | _ -> JNull)))
