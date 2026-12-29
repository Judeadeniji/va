open Va_base
open Driver_lsp_decls
open Driver_lsp_resolve

(* The declaration at a cursor, plus whether rename must stay away
   from this occurrence. Occurrence search covers record field names,
   named arguments, and pattern fields, so rename may start from them.
   An import string is the exception: it names a file, not a
   declaration, and returns [definition_only = true]. *)
type resolved = { decl : decl; definition_only : bool }

let plain decl = { decl; definition_only = false }
let definition_only decl = { decl; definition_only = true }

(* Cursor inside the string of an @import("...") call: the target is
   the imported file itself. *)
let import_string_at ~roots ~documents ~uri target text offset =
  let n = String.length text in
  let rec find_open i =
    if i < 0 || text.[i] = '\n' then None
    else if text.[i] = '"' then Some i
    else find_open (i - 1)
  in
  let rec find_close i =
    if i >= n || text.[i] = '\n' then None
    else if text.[i] = '"' then Some i
    else find_close (i + 1)
  in
  match (find_open (min offset (n - 1)), find_close offset) with
  | Some open_quote, Some close_quote when open_quote < offset -> (
      let before =
        String.sub text 0 open_quote
        |> String.to_seq
        |> Seq.filter (fun c -> c <> ' ' && c <> '\t' && c <> '\n')
        |> String.of_seq
      in
      let is_import =
        let suffix = "@import(" in
        String.length before >= String.length suffix
        && String.sub before
             (String.length before - String.length suffix)
             (String.length suffix)
           = suffix
      in
      if not is_import then None
      else
        let literal =
          String.sub text (open_quote + 1) (close_quote - open_quote - 1)
        in
        match module_text ~roots ~documents ~uri literal with
        | Some (dep_uri, _) ->
            Some
              (definition_only
                 (make ~uri:dep_uri ~kind:KModule ~name:literal
                    ~span:(Span.make 0 0) ~full:(Span.make 0 0)
                    ~detail:("@import(\"" ^ literal ^ "\")")
                    ~synthetic:true ()))
        | None -> None)
  | _ -> None

(* Cursor on a declaration name itself: that declaration. Covers
   fields, variants, payload fields, parameters, and locals, which
   the chain resolver would otherwise look up as uses. *)
let declaration_site ~uri target text offset =
  let rec with_children decls =
    List.concat_map (fun d -> d :: with_children d.dchildren) decls
  in
  let all =
    with_children (declarations ~uri target text) @ locals ~uri target text
  in
  List.find_opt
    (fun d ->
      d.dspan.Span.start_off <= offset
      && offset < d.dspan.end_off && d.dspan <> Span.dummy)
    all

(* Dot shorthand: [.Green] with no type named in front of it. The
   expected type decides in the compiler; here an expected type path
   from a binding annotation or return type (an error union expects
   its error enum) settles it first, and a variant name that exactly
   one visible enum declares is unambiguous without one. Ambiguous
   shorthand returns [None] rather than picking an enum at random. *)
let shorthand_variant ~roots ~documents ~uri target text ~expected word =
  let enums_of decls = List.filter (fun d -> d.dkind = KEnum) decls in
  let own_enums = enums_of (declarations ~uri target text) in
  let imported_enums =
    import_bindings target text
    |> List.concat_map (fun (_, literal, _) ->
        enums_of (members_of_literal ~roots ~documents ~uri target literal))
  in
  let candidates =
    own_enums @ imported_enums
    |> List.concat_map (fun enum ->
        enum.dchildren
        |> List.filter (fun d -> d.dkind = KVariant && d.dname = word))
  in
  let by_expected =
    match expected with
    | None -> None
    | Some path -> (
        match resolve_type_path ~roots ~documents ~uri target text path with
        | Some enum ->
            enum.dchildren
            |> List.find_opt (fun d -> d.dkind = KVariant && d.dname = word)
        | None -> None)
  in
  match by_expected with
  | Some _ as found -> found
  | None -> ( match candidates with [ variant ] -> Some variant | _ -> None)

let field_context_at ~roots ~documents ~uri target text offset =
  (* Only an explicit [name:] counts. A shorthand [Point { x }] is a
     use of the local [x], and the chain resolver owns it. *)
  let explicit =
    match Driver_lsp_pos.word_at text offset with
    | Some (_, _, stop) ->
        let rec skip i =
          if i < String.length text && (text.[i] = ' ' || text.[i] = '\t') then
            skip (i + 1)
          else i
        in
        let i = skip stop in
        i < String.length text
        && text.[i] = ':'
        && (i + 1 >= String.length text || text.[i + 1] <> ':')
    | None -> false
  in
  match Driver_lsp_field_at.field_name_at target text offset with
  | None | Some (Driver_lsp_field_at.Shorthand _) -> None
  | Some
      ( Driver_lsp_field_at.Record_field _ | Driver_lsp_field_at.Named_arg _
      | Driver_lsp_field_at.Shorthand_field _ )
    when not explicit ->
      None
  | Some context -> (
      match context with
      | Driver_lsp_field_at.Record_field (path, name)
      | Driver_lsp_field_at.Pattern_field (path, name) -> (
          match resolve_type_path ~roots ~documents ~uri target text path with
          | Some type_decl ->
              members_of_type ~roots ~documents ~uri target text type_decl
              |> List.find_opt (fun d -> d.dname = name && d.dkind = KField)
              |> Option.map plain
          | None -> None)
      | Driver_lsp_field_at.Named_arg (chain, name) -> (
          match
            resolve_chain ~roots ~at:offset ~documents ~uri target text chain
          with
          | Some callee -> (
              match
                List.find_opt
                  (fun (param_name, _, _) -> param_name = name)
                  callee.dparam_spans
              with
              | Some (_, span, rendered) ->
                  Some
                    (plain
                       (make ~uri:callee.duri ~kind:KParam ~name ~span
                          ~full:span ~detail:rendered ()))
              | None ->
                  callee.dchildren
                  |> List.find_opt (fun d -> d.dname = name)
                  |> Option.map plain)
          | None -> None)
      | Driver_lsp_field_at.Shorthand_field (expected, variant, name) -> (
          match
            shorthand_variant ~roots ~documents ~uri target text ~expected
              variant
          with
          | Some variant_decl ->
              variant_decl.dchildren
              |> List.find_opt (fun d -> d.dname = name && d.dkind = KField)
              |> Option.map plain
          | None -> None)
      | Driver_lsp_field_at.Shorthand _ -> None)

let shorthand_at ~roots ~documents ~uri target text offset =
  match Driver_lsp_pos.word_at text offset with
  | Some (word, start, _)
    when start >= 2
         && text.[start - 1] = '.'
         && (not (Driver_lsp_pos.is_word_char text.[start - 2]))
         && text.[start - 2] <> '.' -> (
      let annotated_type =
        let line_start, _ = Driver_lsp_pos.line_bounds text start in
        let prefix = String.sub text line_start (start - 1 - line_start) in
        (* Look for [: TypePath =] before the dot on this line, for
           positions the AST walk does not reach with an expected
           type, such as a struct field value. A union annotation
           expects its last member, the error enum. *)
        let rec find_colon i =
          if i < 0 then None
          else if prefix.[i] = ':' then Some i
          else find_colon (i - 1)
        in
        match find_colon (String.length prefix - 1) with
        | None -> None
        | Some colon ->
            let rest =
              String.sub prefix (colon + 1) (String.length prefix - colon - 1)
              |> String.trim
            in
            let path_text =
              match String.index_opt rest '=' with
              | Some eq ->
                  String.trim (String.sub rest 0 eq)
                  |> String.split_on_char '|' |> List.rev |> List.hd
                  |> String.trim
              | None -> ""
            in
            let path =
              String.split_on_char '.' path_text
              |> List.map String.trim
              |> List.filter (fun part ->
                  part <> ""
                  && String.for_all
                       (fun c -> Driver_lsp_pos.is_word_char c)
                       part)
            in
            if path = [] then None else Some path
      in
      let from_expected =
        Driver_lsp_expected.expected_enums_at ~roots ~documents ~uri target text
          start
        |> List.concat_map (fun enum -> enum.dchildren)
        |> List.find_opt (fun variant ->
            variant.dkind = KVariant && variant.dname = word)
      in
      match from_expected with
      | Some variant -> Some (plain variant)
      | None ->
          let expected =
            match Driver_lsp_field_at.field_name_at target text offset with
            | Some (Driver_lsp_field_at.Shorthand (Some path)) -> Some path
            | _ -> annotated_type
          in
          shorthand_variant ~roots ~documents ~uri target text ~expected word
          |> Option.map plain)
  | _ -> None

(* Member of a receiver expression: [make_point().x], [xs[0].x],
   [Point { x: 1 }.x], [(p).x]. The chain resolver sees only the
   member name, because what stands before the dot is not an
   identifier. Matching brackets over the token stream keeps strings
   and comments from confusing the match. *)
let receiver_member_at ~roots ~documents ~uri target text offset =
  match Driver_lsp_pos.word_at text offset with
  | Some (member, start, _)
    when start >= 2
         && text.[start - 1] = '.'
         && List.mem text.[start - 2] [ ')'; ']'; '}' ] -> (
      let toks =
        Driver_lsp_scan.tokens target text
        |> List.filter (fun (tok : Va_syntax.Token.t) ->
            tok.span.Span.end_off <= start - 1)
        |> Array.of_list
      in
      let open_kind = function
        | Va_syntax.Token.Punct Va_syntax.Token.RParen ->
            Some Va_syntax.Token.LParen
        | Va_syntax.Token.Punct Va_syntax.Token.RBracket ->
            Some Va_syntax.Token.LBracket
        | Va_syntax.Token.Punct Va_syntax.Token.RBrace ->
            Some Va_syntax.Token.LBrace
        | _ -> None
      in
      let rec match_open i depth =
        if i < 0 then None
        else
          match toks.(i).Va_syntax.Token.kind with
          | Va_syntax.Token.Punct
              ( Va_syntax.Token.RParen | Va_syntax.Token.RBracket
              | Va_syntax.Token.RBrace ) ->
              match_open (i - 1) (depth + 1)
          | Va_syntax.Token.Punct
              ( Va_syntax.Token.LParen | Va_syntax.Token.LBracket
              | Va_syntax.Token.LBrace ) ->
              if depth = 0 then Some i else match_open (i - 1) (depth - 1)
          | _ -> match_open (i - 1) depth
      in
      let chain_before_token i =
        let rec go i acc =
          if i < 0 then acc
          else
            match toks.(i).Va_syntax.Token.kind with
            | Va_syntax.Token.Ident ->
                let acc = toks.(i).Va_syntax.Token.lexeme :: acc in
                if
                  i >= 2
                  && toks.(i - 1).Va_syntax.Token.kind
                     = Va_syntax.Token.Punct Va_syntax.Token.Dot
                then go (i - 2) acc
                else acc
            | _ -> acc
        in
        go i []
      in
      let member_of type_decl =
        members_of_type ~roots ~documents ~uri target text type_decl
        |> List.find_opt (fun d -> d.dname = member)
      in
      let last = Array.length toks - 1 in
      if last < 0 then None
      else
        match open_kind toks.(last).Va_syntax.Token.kind with
        | None -> None
        | Some _ ->
            (match match_open (last - 1) 0 with
              | None -> None
              | Some open_idx -> (
                  let closer = toks.(last).Va_syntax.Token.kind in
                  let chain = chain_before_token (open_idx - 1) in
                  match closer with
                  | Va_syntax.Token.Punct Va_syntax.Token.RParen -> (
                      if chain = [] then
                        (* Parenthesized receiver, with or without a dereference. *)
                        let inner_chain = chain_before_token (last - 1) in
                        match
                          resolve_chain ~roots ~at:offset ~documents ~uri target
                            text inner_chain
                        with
                        | Some decl ->
                            Option.bind
                              (type_decl_of ~roots ~documents ~uri target text
                                 decl)
                              member_of
                        | None -> None
                      else
                        match
                          resolve_chain ~roots ~at:offset ~documents ~uri target
                            text chain
                        with
                        | Some callee ->
                            Option.bind
                              (call_result_type ~roots ~documents ~uri target
                                 text callee)
                              member_of
                        | None -> None)
                  | Va_syntax.Token.Punct Va_syntax.Token.RBracket -> (
                      match
                        resolve_chain ~roots ~at:offset ~documents ~uri target
                          text chain
                      with
                      | Some decl ->
                          Option.bind
                            (element_type_decl_of ~roots ~documents ~uri target
                               text decl)
                            member_of
                      | None -> None)
                  | Va_syntax.Token.Punct Va_syntax.Token.RBrace -> (
                      match
                        resolve_type_path ~roots ~documents ~uri target text
                          chain
                      with
                      | Some type_decl -> member_of type_decl
                      | None -> None)
                  | _ -> None))
            |> Option.map plain)
  | _ -> None

let resolve_at_detailed ?(roots = []) ~documents ~uri target text offset =
  match import_string_at ~roots ~documents ~uri target text offset with
  | Some _ as found -> found
  | None -> (
      match declaration_site ~uri target text offset with
      | Some decl -> Some (plain decl)
      | None -> (
          match field_context_at ~roots ~documents ~uri target text offset with
          | Some _ as found -> found
          | None -> (
              match shorthand_at ~roots ~documents ~uri target text offset with
              | Some _ as found -> found
              | None -> (
                  match
                    receiver_member_at ~roots ~documents ~uri target text offset
                  with
                  | Some _ as found -> found
                  | None ->
                      let chain, _ = Driver_lsp_pos.chain_before text offset in
                      resolve_chain ~roots ~at:offset ~documents ~uri target
                        text chain
                      |> Option.map plain))))

let resolve_at ?(roots = []) ~documents ~uri target text offset =
  Option.map
    (fun resolved -> resolved.decl)
    (resolve_at_detailed ~roots ~documents ~uri target text offset)
