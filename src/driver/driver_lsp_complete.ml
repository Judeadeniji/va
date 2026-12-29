open Driver_lsp_json
open Driver_lsp_decls
module T = Va_syntax.Token

(* LSP CompletionItemKind values. *)
let completion_kind = function
  | KFn -> 3
  | KStruct -> 22
  | KEnum -> 13
  | KType -> 7
  | KConst -> 21
  | KVar -> 6
  | KField -> 5
  | KVariant -> 20
  | KModule -> 9
  | KParam -> 6
  | KTest -> 3

let item ?insert ?(snippet = false) ~label ~kind ~detail ?(doc = "") () =
  JObj
    ([
       ("label", JStr label);
       ("kind", JNum (float_of_int kind));
       ("detail", JStr detail);
     ]
    @ (match insert with
      | Some text ->
          [ ("insertText", JStr text) ]
          @ if snippet then [ ("insertTextFormat", JNum 2.0) ] else []
      | None -> [])
    @
    if doc = "" then []
    else
      [
        ( "documentation",
          JObj [ ("kind", JStr "markdown"); ("value", JStr doc) ] );
      ])

let decl_item ?(method_ = false) (decl : decl) =
  item ~label:decl.dname
    ~kind:(if method_ then 2 else completion_kind decl.dkind)
    ~detail:decl.ddetail ~doc:decl.ddoc ()

let keyword_items =
  let snippet label detail insert =
    item ~label ~kind:15 ~detail ~insert ~snippet:true ()
  in
  let plain label = item ~label ~kind:14 ~detail:"keyword" () in
  [
    snippet "fn" "function declaration" "fn ${1:name}(${2}) {\n\t$0\n}";
    snippet "if" "if expression" "if ${1:condition} {\n\t$0\n}";
    snippet "else" "else branch" "else {\n\t$0\n}";
    snippet "for" "for loop" "for ${1:item} in ${2:items} {\n\t$0\n}";
    snippet "while" "while loop" "while ${1:condition} {\n\t$0\n}";
    snippet "switch" "switch expression"
      "switch ${1:value} {\n\tcase ${2:pattern} => {\n\t\t$0\n\t}\n}";
    snippet "struct" "struct declaration"
      "struct ${1:Name} {\n\t${2:field}: ${3:i32}\n}";
    snippet "enum" "enum declaration" "enum ${1:Name} {\n\t${2:Variant}\n}";
    snippet "test" "test block" "test \"${1:name}\" {\n\t$0\n}";
    snippet "bench" "bench block" "bench \"${1:name}\" {\n\t$0\n}";
    snippet "const" "immutable binding" "const ${1:name} = $0";
    snippet "var" "mutable binding" "var ${1:name} = $0";
    snippet "import" "import a module" "const ${1:name} = @import(\"$2\")";
    snippet "defer" "deferred call" "defer $0";
    snippet "errdefer" "deferred call on error" "errdefer $0";
    snippet "unsafe" "unsafe block" "unsafe {\n\t$0\n}";
    snippet "comptime" "comptime block" "comptime {\n\t$0\n}";
    snippet "return" "return from function" "return $0";
    plain "pub";
    plain "type";
    plain "break";
    plain "continue";
    plain "case";
    plain "extern";
    plain "true";
    plain "false";
    plain "null";
  ]

(* Is the cursor inside the string of an @import("...") call? Returns the
   partial path typed so far. *)
let import_partial text offset =
  let needle = "@import" in
  let rec find_last i acc =
    if i + String.length needle > offset then acc
    else if String.sub text i (String.length needle) = needle then
      find_last (i + 1) (Some i)
    else find_last (i + 1) acc
  in
  match find_last 0 None with
  | None -> None
  | Some start ->
      let i = ref (start + String.length needle) in
      while !i < offset && (text.[!i] = ' ' || text.[!i] = '\t') do
        incr i
      done;
      if !i < offset && text.[!i] = '(' then (
        incr i;
        while !i < offset && (text.[!i] = ' ' || text.[!i] = '\t') do
          incr i
        done;
        if !i < offset && text.[!i] = '"' then
          let partial = String.sub text (!i + 1) (offset - !i - 1) in
          if String.contains partial '"' || String.contains partial '\n' then
            None
          else Some partial
        else None)
      else None

let import_items ~uri =
  let stdlib =
    List.map
      (fun name ->
        item ~label:name ~kind:9 ~detail:"standard library package" ())
      Driver_modules.stdlib_names
  in
  let dir = Filename.dirname (path_of_uri uri) in
  let current = Filename.basename (path_of_uri uri) in
  let siblings =
    try
      Sys.readdir dir |> Array.to_list
      |> List.filter_map (fun entry ->
          let path = Filename.concat dir entry in
          if
            Filename.check_suffix entry ".va"
            && entry <> current
            && not (Sys.is_directory path)
          then
            Some
              (item
                 ~label:("./" ^ Filename.chop_suffix entry ".va")
                 ~kind:17 ~detail:"local module" ())
          else if
            Sys.is_directory path
            && Sys.file_exists (Filename.concat path "index.va")
          then
            Some (item ~label:("./" ^ entry) ~kind:19 ~detail:"local module" ())
          else None)
    with Sys_error _ -> []
  in
  stdlib @ siblings

(* Intrinsic completion: the cursor is right after [@] or after a
   partial intrinsic name. Items insert the name and a parenthesized
   argument snippet; the [@] the user typed stays. *)
let intrinsic_items =
  List.map
    (fun (intrinsic : Driver_lsp_intrinsics.t) ->
      item ~label:intrinsic.name ~kind:3 ~detail:intrinsic.signature
        ~doc:(Driver_lsp_intrinsics.hover_markdown intrinsic)
        ~insert:intrinsic.snippet ~snippet:true ())
    Driver_lsp_intrinsics.all

let at_intrinsic text offset =
  let start = ref offset in
  while !start > 0 && Driver_lsp_pos.is_word_char text.[!start - 1] do
    decr start
  done;
  if !start = 0 || text.[!start - 1] <> '@' then false
  else
    (* Not inside a string or a line comment on this line. *)
    let line_start, _ = Driver_lsp_pos.line_bounds text offset in
    let prefix = String.sub text line_start (!start - 1 - line_start) in
    let quotes =
      String.fold_left
        (fun count c -> if c = '"' then count + 1 else count)
        0 prefix
    in
    quotes mod 2 = 0
    &&
    let rec has_comment i =
      i + 1 < String.length prefix
      && ((prefix.[i] = '/' && prefix.[i + 1] = '/') || has_comment (i + 1))
    in
    not (has_comment 0)

(* Receiver chain when the cursor is in member position: [alias.] or
   [alias.part]. Returns the chain without the partial member. *)
let member_receiver text offset =
  let chain, _ = Driver_lsp_pos.chain_before text offset in
  let before = max 0 (offset - 1) in
  if offset > 0 && text.[before] = '.' then
    (* Cursor right after the dot. When a member name already follows the
       cursor it is part of the chain and not part of the receiver. *)
    match Driver_lsp_pos.word_at text offset with
    | Some (_, start, _) when start = offset -> (
        match List.rev chain with
        | _member :: receiver_rev ->
            if receiver_rev = [] then None else Some (List.rev receiver_rev)
        | [] -> None)
    | _ -> if chain = [] then None else Some chain
  else
    match Driver_lsp_pos.word_at text offset with
    | Some (_, start, _) when start >= 1 && text.[start - 1] = '.' -> (
        match List.rev chain with
        | _partial :: receiver_rev -> Some (List.rev receiver_rev)
        | [] -> None)
    | _ -> None

let member_items ~cache ?(roots = []) ~documents ~uri target text offset
    receiver =
  let items decls =
    Driver_lsp_types.enrich_decls ~cache ~roots ~documents ~target decls
    |> List.map (fun member -> decl_item ~method_:(member.dkind = KFn) member)
  in
  match receiver with
  | [ alias ]
    when List.exists
           (fun (name, _, _) -> name = alias)
           (import_bindings target text) ->
      Driver_lsp_resolve.module_members ~roots ~documents ~uri target text alias
      |> items
  | _ -> (
      match
        Driver_lsp_resolve.resolve_chain ~roots ~at:offset ~documents ~uri
          target text receiver
      with
      | Some decl
        when match decl.dkind with
             | KStruct | KEnum | KType -> true
             | _ -> false ->
          Driver_lsp_resolve.members_of_type ~roots ~documents ~uri target text
            decl
          |> items
      | Some decl -> (
          match
            Driver_lsp_resolve.type_decl_of ~roots ~documents ~uri target text
              decl
          with
          | Some type_decl ->
              Driver_lsp_resolve.members_of_type ~roots ~documents ~uri target
                text type_decl
              |> items
          | None -> [])
      | None -> (
          (* Receiver is a value whose declaration resolve_chain could not
             type, or a field chain: try resolving the receiver as a type
             path first, then give up honestly with no items. *)
          match
            Driver_lsp_resolve.resolve_type_path ~roots ~documents ~uri target
              text receiver
          with
          | Some type_decl ->
              Driver_lsp_resolve.members_of_type ~roots ~documents ~uri target
                text type_decl
              |> items
          | None -> []))

let general_items ~cache ?(roots = []) ~documents ~uri target text =
  let own = declarations ~uri target text in
  let local = locals ~uri target text in
  let seen = ref [] in
  let dedupe decls =
    List.filter
      (fun decl ->
        if List.mem decl.dname !seen then false
        else (
          seen := decl.dname :: !seen;
          true))
      decls
  in
  let enrich decls =
    Driver_lsp_types.enrich_decls ~cache ~roots ~documents ~target decls
  in
  let decl_items = List.map decl_item (enrich (dedupe own)) in
  let local_items =
    local
    |> List.filter (fun d ->
        d.dkind = KParam || d.dkind = KVar || d.dkind = KConst)
    |> dedupe |> enrich |> List.map decl_item
  in
  let type_items =
    List.map
      (fun name -> item ~label:name ~kind:7 ~detail:"builtin type" ())
      builtin_types
  in
  decl_items @ local_items @ type_items @ keyword_items

let completion ~cache ?(roots = []) ~documents ~uri target text offset =
  match import_partial text offset with
  | Some _ -> import_items ~uri
  | None -> (
      if at_intrinsic text offset then intrinsic_items
      else
        match member_receiver text offset with
        | Some receiver ->
            member_items ~cache ~roots ~documents ~uri target text offset
              receiver
        | None -> general_items ~cache ~roots ~documents ~uri target text)

(* Signature help: find the unmatched open paren before the cursor over
   the token stream, count top-level commas inside it, and resolve the
   callee chain in front of it. *)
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
                   | _ -> true ->
                let expected =
                  match
                    Driver_lsp_field_at.field_name_at target text
                      arr.(open_idx - 1).T.span.Va_base.Span.start_off
                  with
                  | Some (Driver_lsp_field_at.Shorthand expected) -> expected
                  | _ -> None
                in
                Driver_lsp_at.shorthand_variant ~roots ~documents ~uri target
                  text ~expected word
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
          | _ -> JNull))
