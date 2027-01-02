open Driver_lsp_json
open Driver_lsp_decls
module T = Va_syntax.Token
module A = Va_syntax.Ast

(* Completion contexts, in the order they are recognized: import
   paths, intrinsics, attributes, switch cases, members after a dot,
   shorthand variants, named arguments and record fields, type
   positions, and the general list (declarations, locals, builtin
   types, keywords, auto-imports). Items are lean; documentation
   arrives through completionItem/resolve. *)

let keyword_items =
  let snippet ?filter label detail insert =
    Driver_lsp_item.item ~label ~kind:15 ~detail ~insert ~snippet:true ?filter
      ()
  in
  let plain label = Driver_lsp_item.item ~label ~kind:14 ~detail:"keyword" () in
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
    snippet ~filter:"enumerror enum(error)" "enum(error)"
      "error enum declaration" "enum(error) ${1:Name}Error {\n\t${2:Variant}\n}";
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

(* Is the cursor inside the string of an @import("...") call?
   Returns the typed path text and the offset where it starts
   (just after the opening quote). An @import spelled inside an
   ordinary string or a comment is not an import, so path items
   never leak into string literals. *)
let import_partial text offset =
  let needle = "@import" in
  let rec find_last i acc =
    if i + String.length needle > offset then acc
    else if String.sub text i (String.length needle) = needle then
      find_last (i + 1) (Some i)
    else find_last (i + 1) acc
  in
  let clean_prefix start =
    let line_start, _ = Driver_lsp_pos.line_bounds text start in
    let rec scan i in_string =
      if i >= start then not in_string
      else if in_string then
        if text.[i] = '\\' then scan (i + 2) true
        else scan (i + 1) (text.[i] <> '"')
      else if text.[i] = '"' then scan (i + 1) true
      else if text.[i] = '/' && i + 1 < start && text.[i + 1] = '/' then false
      else scan (i + 1) false
    in
    scan line_start false
    && (start = 0
       || not
            (Driver_lsp_pos.is_word_char text.[start - 1]
            || text.[start - 1] = '@'))
  in
  match find_last 0 None with
  | None -> None
  | Some start when not (clean_prefix start) -> None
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
          else Some (partial, !i + 1)
        else None)
      else None

(* Import path completion: package names (standard library,
   dependencies, [alias] names from the importing file's own
   va.toml) while no [/] is typed, then files and folders under
   the typed folder, relative to the importing file. A typed
   [name/] where [name] is a dependency or alias completes inside
   that package. The list is incomplete by design: typing must
   re-query, because the candidates change at every [/]. *)
let import_items ~uri text offset (typed, content_start) =
  let replace = (content_start, offset) in
  let from_file = path_of_uri uri in
  let base_dir = Filename.dirname from_file in
  let path_items ~base_dir ~typed =
    Driver_lsp_path_complete.items ~text ~replace ~base_dir ~typed
      ~mode:Driver_lsp_path_complete.Import
  in
  match String.index_opt typed '/' with
  | Some slash -> (
      let head = String.sub typed 0 slash in
      if head = "." || head = ".." || head = "" then path_items ~base_dir ~typed
      else
        match Driver_modules.import_name_target_dir ~from_file head with
        | Some dir ->
            (* Complete inside the named package, keeping the
               [name/] spelling the user typed. *)
            let rest =
              String.sub typed (slash + 1) (String.length typed - slash - 1)
            in
            Driver_lsp_path_complete.items ~text
              ~replace:(content_start + slash + 1, offset)
              ~base_dir:dir ~typed:rest ~mode:Driver_lsp_path_complete.Import
            |> List.map (fun item ->
                match item with
                | JObj fields ->
                    let prefix value =
                      match value with
                      | JStr label -> JStr (head ^ "/" ^ label)
                      | other -> other
                    in
                    JObj
                      (List.map
                         (fun (key, value) ->
                           match key with
                           | "label" | "filterText" -> (key, prefix value)
                           | "sortText" -> (
                               match value with
                               | JStr sort when String.length sort > 0 ->
                                   ( key,
                                     JStr
                                       (String.sub sort 0 1 ^ head ^ "/"
                                       ^ String.sub sort 1
                                           (String.length sort - 1)) )
                               | other -> (key, other))
                           | "textEdit" -> (
                               match value with
                               | JObj edit ->
                                   ( key,
                                     JObj
                                       (List.map
                                          (fun (k, v) ->
                                            if k = "newText" then (k, prefix v)
                                            else if k = "range" then
                                              ( k,
                                                Driver_lsp_pos.range_json text
                                                  content_start offset )
                                            else (k, v))
                                          edit) )
                               | other -> (key, other))
                           | _ -> (key, value))
                         fields)
                | other -> other)
        | None -> path_items ~base_dir ~typed)
  | None ->
      let deps, aliases = Driver_modules.manifest_import_names ~from_file in
      let name_items detail names =
        List.map
          (fun label ->
            Driver_lsp_path_complete.name_item ~text ~replace ~label ~detail)
          names
      in
      let drill label detail =
        Driver_lsp_path_complete.folder_item ~text ~replace ~label ~detail
      in
      name_items "standard library package" Driver_modules.stdlib_names
      @ name_items "dependency" deps
      @ List.map
          (fun label ->
            let detail =
              match Driver_modules.alias_info ~from_file label with
              | Some (_, written, resolved) ->
                  let target =
                    if
                      resolved <> written
                      && (not (String.contains resolved '/'))
                      && not (String.starts_with ~prefix:"." resolved)
                    then resolved
                    else written
                  in
                  "alias of " ^ target
              | None -> "import alias"
            in
            Driver_lsp_path_complete.name_item ~text ~replace ~label ~detail)
          aliases
      @ path_items ~base_dir ~typed
      @ [
          drill "./" "relative to this file";
          drill "../" "relative to the parent folder";
        ]

let at_intrinsic text offset =
  let start = ref offset in
  while !start > 0 && Driver_lsp_pos.is_word_char text.[!start - 1] do
    decr start
  done;
  if !start = 0 || text.[!start - 1] <> '@' then false
  else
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

(* Attributes the compiler implements. Recognized but unimplemented
   attributes (#[blocking], #[repr], ...) are left out: completing
   them would insert code the compiler refuses. *)
let attribute_items =
  let snippet label detail insert =
    Driver_lsp_item.item ~label ~kind:15 ~detail ~insert ~snippet:true ()
  in
  [
    snippet "inline" "inline this function" "inline";
    snippet "cold" "mark this function cold" "cold";
    snippet "deprecated" "warn at call sites" "deprecated(\"$1\")";
    snippet "allow" "silence one warning here" "allow($1)";
    snippet "c" "C layout for this struct" "c";
    snippet "packed" "packed layout for this struct" "packed";
    snippet "align" "alignment for this struct" "align($1)";
    snippet "callconv" "calling convention" "callconv(\"$1\")";
    snippet "link" "link a library" "link(\"$1\")";
    snippet "tag" "tag this test" "tag(\"$1\")";
  ]

let at_attribute text offset =
  let line_start, _ = Driver_lsp_pos.line_bounds text offset in
  let prefix = String.sub text line_start (offset - line_start) in
  let rec find i =
    if i + 1 >= String.length prefix then false
    else if prefix.[i] = '#' && prefix.[i + 1] = '[' then
      not (String.contains (String.sub prefix i (String.length prefix - i)) ']')
    else find (i + 1)
  in
  find 0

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
  let decl_items = List.map Driver_lsp_item.decl_item (enrich (dedupe own)) in
  let local_items =
    local
    |> List.filter (fun d ->
        d.dkind = KParam || d.dkind = KVar || d.dkind = KConst)
    |> dedupe |> enrich
    |> List.map Driver_lsp_item.decl_item
  in
  let type_items =
    List.map
      (fun name ->
        Driver_lsp_item.item ~label:name ~kind:7 ~detail:"builtin type" ())
      builtin_types
  in
  (* The panic family needs no import and has no declaration, so
     nothing else offers it. A user declaration with the same name
     shadows it and wins the slot. *)
  let builtin_items =
    Driver_lsp_builtins.all
    |> List.filter (fun (builtin : Driver_lsp_builtins.t) ->
        not (List.mem builtin.name !seen))
    |> List.map Driver_lsp_item.builtin_fn_item
  in
  decl_items @ local_items @ type_items @ builtin_items @ keyword_items
  @ Driver_lsp_autoimport.items ~roots ~documents ~uri target text

(* The dot the cursor is completing after, and the partial word after
   it: [point.|], [point.x|], [.Gre|]. [None] when the cursor is not
   after a dot. A range or spread dot ([1..], [...xs]) is not a
   member dot. *)
let dot_context text offset =
  let partial_start, partial_end =
    match Driver_lsp_pos.word_at text offset with
    | Some (_, start, stop) when start <= offset && offset <= stop ->
        (start, stop)
    | _ -> (offset, offset)
  in
  if partial_start = 0 || text.[partial_start - 1] <> '.' then None
  else
    let dot = partial_start - 1 in
    if dot > 0 && text.[dot - 1] = '.' then None
    else if
      partial_end < String.length text
      && text.[partial_end] = '.'
      && partial_start = partial_end
    then None
    else Some (dot, partial_start, partial_end)

(* Start of the receiver expression ending at [receiver_end]: a name
   chain, a bracketed expression ([make()], [xs[0]], [Point { .. }],
   [(p)]), or a string literal. *)
let receiver_span target text receiver_end =
  let chain, chain_start = Driver_lsp_pos.chain_before text receiver_end in
  if chain <> [] then Some (chain_start, Some chain)
  else if receiver_end = 0 then None
  else
    match text.[receiver_end - 1] with
    | ')' | ']' | '}' ->
        let toks =
          Driver_lsp_scan.tokens target text
          |> List.filter (fun (tok : T.t) ->
              tok.span.Va_base.Span.end_off <= receiver_end)
          |> Array.of_list
        in
        let rec match_open i depth =
          if i < 0 then None
          else
            match toks.(i).T.kind with
            | T.Punct (T.RParen | T.RBracket | T.RBrace) ->
                match_open (i - 1) (depth + 1)
            | T.Punct (T.LParen | T.LBracket | T.LBrace) ->
                if depth = 0 then Some toks.(i).T.span.Va_base.Span.start_off
                else match_open (i - 1) (depth - 1)
            | _ -> match_open (i - 1) depth
        in
        let last = Array.length toks - 1 in
        if last < 1 then None
        else
          Option.map
            (fun open_start ->
              (* A call or record receiver starts at its callee or
                 type name, before the bracket: [make_point().],
                 [Point { x: 1 }.]. *)
              let before_chain, before_start =
                Driver_lsp_pos.chain_before text open_start
              in
              if before_chain <> [] then (before_start, None)
              else (open_start, None))
            (match_open (last - 1) 0)
    | '"' ->
        let rec find_open i =
          if i < 0 || text.[i] = '\n' then None
          else if text.[i] = '"' then Some i
          else find_open (i - 1)
        in
        Option.map (fun start -> (start, None)) (find_open (receiver_end - 2))
    | _ -> None

let member_items ~cache ~roots ~documents ~uri target text dot partial_end =
  (* [maybe.?.] unwraps the optional first; the receiver for typing
     is the whole [maybe.?], the chain is [maybe]. *)
  let receiver_end = dot in
  let chain_hint =
    if dot >= 2 && text.[dot - 1] = '?' && text.[dot - 2] = '.' then
      let chain, start = Driver_lsp_pos.chain_before text (dot - 2) in
      if chain = [] then None else Some (start, Some chain)
    else receiver_span target text receiver_end
  in
  match chain_hint with
  | None -> []
  | Some (receiver_start, chain) -> (
      match
        Driver_lsp_infer.receiver_members ~cache ~roots ~documents ~uri target
          text ~receiver_start ~receiver_end ~partial_end ~chain
      with
      | None -> []
      | Some (Driver_lsp_infer.Decls (members, subst)) ->
          let members =
            Driver_lsp_types.enrich_decls ~cache ~roots ~documents ~target
              members
          in
          List.map
            (fun member ->
              let detail =
                Driver_lsp_infer.substitute subst member.ddetail
                ^
                match member.dfinisher_for with
                | Some type_name -> " (finishes must-consume " ^ type_name ^ ")"
                | None -> ""
              in
              Driver_lsp_item.decl_item member ~method_:(member.dkind = KFn)
                ~detail)
            members
      | Some (Driver_lsp_infer.Builtin_len receiver_ty) ->
          [
            Driver_lsp_item.builtin_item ~label:"len" ~kind:5
              ~detail:"len: usize"
              ~doc:
                ("Length of this `" ^ receiver_ty
               ^ "` in elements (bytes for `str`).");
          ]
      | Some (Driver_lsp_infer.Record_fields fields) ->
          List.map
            (fun (name, ty) ->
              Driver_lsp_item.builtin_item ~label:name ~kind:5
                ~detail:(name ^ ": " ^ ty)
                ~doc:"")
            fields
      | Some (Driver_lsp_infer.Tuple_indices indices) ->
          List.map
            (fun (index, ty) ->
              Driver_lsp_item.builtin_item ~label:index ~kind:5
                ~detail:(index ^ ": " ^ ty)
                ~doc:"")
            indices)

(* Shorthand members: [.Green], [.make(...)], [.on_buf(...)] with no
   type named. Only an expected type from the context decides; with
   no expected type the shorthand is invalid, so nothing is offered
   rather than guessing some visible type the compiler would reject
   anyway. Variants and type methods (no [self] receiver) are
   offered; fields and instance methods cannot be constructed by
   shorthand, so they are not. *)
let shorthand_items ~roots ~documents ~uri target text dot =
  let expected =
    match
      Driver_lsp_infer.expected_types_at ~roots ~documents ~uri target text
        (dot + 1)
    with
    | [] ->
        let placeholder = "__va_complete" in
        let text =
          String.sub text 0 (dot + 1)
          ^ placeholder
          ^ String.sub text (dot + 1) (String.length text - dot - 1)
        in
        Driver_lsp_infer.expected_types_at ~roots ~documents ~uri target text
          (dot + 1)
    | expected -> expected
  in
  let has_self (decl : decl) =
    List.exists
      (fun param ->
        let name =
          match String.index_opt param ':' with
          | Some colon -> String.trim (String.sub param 0 colon)
          | None -> param
        in
        name = "self")
      decl.dparams
  in
  expected
  |> List.concat_map (fun type_decl ->
      Driver_lsp_resolve.members_of_type ~roots ~documents ~uri target text
        type_decl
      |> List.filter (fun decl ->
          Driver_lsp_resolve.visible_from ~uri decl
          && (decl.dkind = KVariant
             || decl.dkind = KFn
                && (not (has_self decl))
                && decl.dparent = Some type_decl.dname))
      |> List.map (fun member ->
          Driver_lsp_item.decl_item member ~method_:(member.dkind = KFn)
            ~sort:("a" ^ member.dname)))
  |> List.sort_uniq (fun a b ->
      compare
        (field "detail" a, field "label" a)
        (field "detail" b, field "label" b))

let type_items ~cache ~roots ~documents ~uri target text =
  general_items ~cache ~roots ~documents ~uri target text
  |> List.filter (fun item ->
      match field "kind" item with
      | Some (JNum kind) -> kind = 7.0 || kind = 13.0 || kind = 22.0
      | _ -> false)

let in_literal_or_comment target text offset =
  Driver_lsp_scan.tokens target text
  |> List.exists (fun (tok : T.t) ->
      tok.span.Va_base.Span.start_off < offset
      && offset < tok.span.end_off
      &&
      match tok.kind with
      | T.Literal _ | T.Doc_comment _ -> true
      | T.Eof | T.Ident | T.Keyword _ | T.Attribute_open | T.Intrinsic
      | T.Newline | T.Punct _ ->
          false)

let completion ~cache ?(roots = []) ~documents ~uri ?trigger target text offset
    =
  match import_partial text offset with
  | Some partial -> (true, import_items ~uri text offset partial)
  | None when trigger = Some "/" ->
      (* [/] only triggers suggestion for path drilling; in code it
         is division and must not pop a completion list. *)
      (false, [])
  | None when in_literal_or_comment target text offset -> (false, [])
  | None ->
      ( false,
        if at_intrinsic text offset then
          List.map Driver_lsp_item.intrinsic_item Driver_lsp_intrinsics.all
        else if at_attribute text offset then attribute_items
        else
          match
            Driver_lsp_complete_ctx.case_items ~roots ~documents ~uri target
              text offset
          with
          | Some items -> items
          | None -> (
              match dot_context text offset with
              | Some (dot, _partial_start, partial_end) ->
                  let receiver_char = if dot = 0 then ' ' else text.[dot - 1] in
                  if
                    Driver_lsp_pos.is_word_char receiver_char
                    || List.mem receiver_char [ ')'; ']'; '}'; '"'; '?' ]
                  then
                    member_items ~cache ~roots ~documents ~uri target text dot
                      partial_end
                  else shorthand_items ~roots ~documents ~uri target text dot
              | None ->
                  let fields =
                    Driver_lsp_complete_ctx.field_items ~roots ~documents ~uri
                      target text offset
                  in
                  if fields <> [] then
                    fields
                    @ general_items ~cache ~roots ~documents ~uri target text
                  else if
                    Driver_lsp_complete_ctx.in_type_position target text offset
                  then type_items ~cache ~roots ~documents ~uri target text
                  else general_items ~cache ~roots ~documents ~uri target text)
      )

(* completionItem/resolve: the initial list carries only a reference;
   highlighting an item re-reads its declaration and adds the
   documentation (hover form plus doc comment) and the enriched
   detail. An item whose reference no longer resolves comes back
   unchanged rather than with invented documentation. *)
let resolve_item ~cache ~roots ~documents ~target item =
  let data = field "data" item in
  let data_field name =
    Option.bind data (fun data -> Option.bind (field name data) as_string)
  in
  let with_documentation detail documentation =
    let fields =
      match item with
      | JObj fields ->
          List.filter
            (fun (name, _) -> name <> "detail" && name <> "documentation")
            fields
      | _ -> []
    in
    JObj
      (fields
      @ [ ("detail", JStr detail) ]
      @
      if documentation = "" then []
      else
        [
          ( "documentation",
            JObj [ ("kind", JStr "markdown"); ("value", JStr documentation) ] );
        ])
  in
  let documentation_of decl =
    let hover = if decl.dhover <> "" then decl.dhover else decl.ddetail in
    "```va\n" ^ hover ^ "\n```"
    ^ if decl.ddoc = "" then "" else "\n\n" ^ decl.ddoc
  in
  match data_field "va" with
  | Some "intrinsic" -> (
      match Option.bind (data_field "name") Driver_lsp_intrinsics.find with
      | Some intrinsic ->
          with_documentation intrinsic.signature
            (Driver_lsp_intrinsics.hover_markdown intrinsic)
      | None -> item)
  | Some ("builtin" | "synthetic") ->
      let detail = Option.value (data_field "detail") ~default:"" in
      let doc = Option.value (data_field "doc") ~default:"" in
      let note = Option.value (data_field "note") ~default:"" in
      let documentation =
        (if detail = "" then "" else "```va\n" ^ detail ^ "\n```")
        ^ (if note = "" then "" else "\n\n" ^ note)
        ^ if doc = "" then "" else "\n\n" ^ doc
      in
      with_documentation detail documentation
  | Some "decl" -> (
      match (data_field "uri", data_field "name") with
      | Some decl_uri, Some name -> (
          let start =
            Option.bind data (fun data ->
                Option.bind (field "start" data) as_int)
          in
          match Driver_lsp_resolve.text_of_uri ~documents decl_uri with
          | None -> item
          | Some decl_text -> (
              let rec with_children decls =
                List.concat_map (fun d -> d :: with_children d.dchildren) decls
              in
              let candidates =
                with_children (declarations ~uri:decl_uri target decl_text)
                @ locals ~uri:decl_uri target decl_text
              in
              let decl =
                candidates
                |> List.filter (fun decl ->
                    decl.dname = name
                    &&
                    match start with
                    | Some start -> decl.dspan.Va_base.Span.start_off = start
                    | None -> true)
                |> function
                | first :: _ -> Some first
                | [] -> None
              in
              match decl with
              | None -> item
              | Some decl ->
                  let decl =
                    match
                      Driver_lsp_types.enrich_decls ~cache ~roots ~documents
                        ~target [ decl ]
                    with
                    | enriched :: _ -> enriched
                    | [] -> decl
                  in
                  let detail =
                    Option.value (data_field "detail") ~default:decl.ddetail
                  in
                  with_documentation detail (documentation_of decl)))
      | _ -> item)
  | _ -> item

let signature_help = Driver_lsp_sighelp.signature_help
