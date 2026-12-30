open Driver_lsp_json
open Driver_lsp_decls
module T = Va_syntax.Token

let signature_help ~cache ?(roots = []) ~documents ~uri target text offset =
  let toks =
    Driver_lsp_scan.tokens target text
    |> List.filter (fun (tok : T.t) -> tok.span.Va_base.Span.end_off <= offset)
  in
  let arr = Array.of_list toks in
  (* Find the unmatched opener the cursor sits inside. A brace
     opener is a struct literal candidate; a paren opener is a
     call. The brace scan runs first and only wins when the name
     before it resolves to a struct, so a plain block inside a
     call still gets the call's signature help. *)
  let scan want_brace =
    let rec go i depth commas =
      if i < 0 then None
      else
        match arr.(i).T.kind with
        | T.Punct (T.RParen | T.RBracket | T.RBrace) ->
            go (i - 1) (depth + 1) commas
        | T.Punct T.LBracket ->
            if depth > 0 then go (i - 1) (depth - 1) commas
            else go (i - 1) depth commas
        | T.Punct T.LBrace ->
            if depth > 0 then go (i - 1) (depth - 1) commas
            else if want_brace then Some (i, commas)
            else go (i - 1) depth commas
        | T.Punct T.LParen ->
            if depth > 0 then go (i - 1) (depth - 1) commas
            else if want_brace then go (i - 1) depth commas
            else Some (i, commas)
        | T.Punct T.Comma when depth = 0 -> go (i - 1) depth (commas + 1)
        | _ -> go (i - 1) depth commas
    in
    go (Array.length arr - 1) 0 0
  in
  let brace_candidate = scan true in
  let paren_candidate = scan false in
  (* The brace candidate counts only when it is nearer than the
     paren candidate: inside [Point { x: f(|)] the call wins,
     inside [f(Point { x: |)] the literal wins. *)
  let opener =
    match (brace_candidate, paren_candidate) with
    | Some (brace_idx, brace_commas), Some (paren_idx, _)
      when brace_idx > paren_idx ->
        Some (brace_idx, brace_commas, true)
    | Some (brace_idx, brace_commas), None ->
        Some (brace_idx, brace_commas, true)
    | _, Some (paren_idx, paren_commas) -> Some (paren_idx, paren_commas, false)
    | None, None -> None
  in
  match opener with
  | None -> JNull
  | Some (open_idx, commas, is_brace) -> (
      (* Callee chain immediately before the opener. A generic
         struct literal writes the type arguments first
         ([Box(i32) { value: 1 }]), so a brace preceded by a
         closing paren chains from before the matching open paren. *)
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
      let callee =
        if
          is_brace && open_idx >= 1
          && arr.(open_idx - 1).T.kind = T.Punct T.RParen
        then
          let rec matching i depth =
            if i < 0 then None
            else
              match arr.(i).T.kind with
              | T.Punct T.RParen -> matching (i - 1) (depth + 1)
              | T.Punct T.LParen ->
                  if depth = 1 then Some i else matching (i - 1) (depth - 1)
              | _ -> matching (i - 1) depth
          in
          match matching (open_idx - 1) 0 with
          | Some paren_idx -> chain (paren_idx - 1) []
          | None -> []
        else chain (open_idx - 1) []
      in
      let intrinsic =
        if (not is_brace) && open_idx >= 1 then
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
          (* A struct literal is a constructor like any other: the
             fields are its parameters, in declaration order, each
             carrying its own doc comment, and the struct doc is
             the signature documentation. A brace whose name does
             not resolve to a struct with fields is a plain block
             and gets nothing. *)
          let struct_fields decl =
            let own =
              List.filter (fun child -> child.dkind = KField) decl.dchildren
            in
            let inherited =
              Driver_lsp_resolve.members_of_type ~roots ~documents ~uri target
                text decl
              |> List.filter (fun member ->
                  member.dkind = KField
                  && not
                       (List.exists
                          (fun field -> field.dname = member.dname)
                          own))
            in
            own @ inherited
          in
          let signature_of decl =
            if is_brace then
              match decl.dkind with
              | KStruct | KType | KFn -> (
                  match struct_fields decl with
                  | [] -> None
                  | fields ->
                      let params =
                        List.map
                          (fun field -> (field.ddetail, field.ddoc))
                          fields
                      in
                      let label =
                        decl.dname ^ " { "
                        ^ String.concat ", " (List.map fst params)
                        ^ " }"
                      in
                      Some (label, params))
              | KEnum | KConst | KVar | KField | KVariant | KModule | KParam
              | KTest ->
                  None
            else if decl.dkind = KFn || decl.dparams <> [] then
              let params =
                List.map
                  (fun param ->
                    let name =
                      match String.index_opt param ':' with
                      | Some colon -> String.trim (String.sub param 0 colon)
                      | None -> param
                    in
                    let doc =
                      match
                        List.find_opt
                          (fun child ->
                            child.dkind = KField && child.dname = name)
                          decl.dchildren
                      with
                      | Some field -> field.ddoc
                      | None -> ""
                    in
                    (param, doc))
                  decl.dparams
              in
              Some (decl.ddetail, params)
            else None
          in
          (* A type and a constructor function may share a name
             ([struct Meter] beside [fn Meter(v)]); chain
             resolution returns the first declaration, but the
             opener says which namespace is meant: a paren calls
             the function, a brace constructs the struct. *)
          let resolved =
            match resolved with
            | Some decl when signature_of decl <> None -> resolved
            | _ -> (
                match List.rev callee with
                | [] -> resolved
                | name :: _ -> (
                    let candidates =
                      declarations ~uri target text
                      @
                      match callee with
                      | head :: _ :: _ ->
                          Driver_lsp_resolve.module_members ~roots ~documents
                            ~uri target text head
                      | _ -> []
                    in
                    match
                      List.find_opt
                        (fun candidate ->
                          candidate.dname = name
                          && signature_of candidate <> None)
                        candidates
                    with
                    | Some _ as found -> found
                    | None -> resolved))
          in
          match resolved with
          | Some decl when signature_of decl <> None ->
              let label, params =
                match signature_of decl with
                | Some signature -> signature
                | None -> (decl.ddetail, [])
              in
              let decl =
                match
                  Driver_lsp_types.enrich_decls ~cache ~roots ~documents ~target
                    [ decl ]
                with
                | enriched :: _ -> enriched
                | [] -> decl
              in
              let label = if is_brace then label else decl.ddetail in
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
                    (fun (param, _) -> param_name param = name)
                    params
                else None
              in
              let active =
                match named_active with
                | Some index -> index
                | None -> (
                    match params with
                    | [] -> 0
                    | _ -> min commas (List.length params - 1))
              in
              JObj
                [
                  ( "signatures",
                    JArr
                      [
                        JObj
                          ([
                             ("label", JStr label);
                             ( "parameters",
                               JArr
                                 (List.map
                                    (fun (param, doc) ->
                                      JObj
                                        ([ ("label", JStr param) ]
                                        @
                                        if doc = "" then []
                                        else
                                          [
                                            ( "documentation",
                                              JObj
                                                [
                                                  ("kind", JStr "markdown");
                                                  ("value", JStr doc);
                                                ] );
                                          ]))
                                    params) );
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
              | [ name ] when not is_brace -> (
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
