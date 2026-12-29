open Va_base
open Driver_lsp_json
open Driver_lsp_decls
module T = Va_syntax.Token

let token_types =
  [
    "keyword";
    "type";
    "struct";
    "enum";
    "function";
    "method";
    "variable";
    "parameter";
    "property";
    "enumMember";
    "string";
    "number";
    "comment";
    "operator";
    "namespace";
  ]

let token_modifiers = [ "declaration"; "readonly" ]

let legend_json =
  JObj
    [
      ("tokenTypes", JArr (List.map (fun s -> JStr s) token_types));
      ("tokenModifiers", JArr (List.map (fun s -> JStr s) token_modifiers));
    ]

(* Indexes into [token_types]. *)
let t_keyword = 0
let t_type = 1
let t_struct = 2
let t_enum = 3
let t_function = 4
let t_method = 5
let t_variable = 6
let t_parameter = 7
let t_property = 8
let t_enum_member = 9
let t_string = 10
let t_number = 11
let t_comment = 12
let t_operator = 13
let t_namespace = 14
let m_declaration = 1
let m_readonly = 2

type sem = { sstart : int; sstop : int; stype : int; smods : int }

let kind_type = function
  | KFn -> t_function
  | KStruct -> t_struct
  | KEnum -> t_enum
  | KType -> t_type
  | KConst | KVar -> t_variable
  | KField -> t_property
  | KVariant -> t_enum_member
  | KModule -> t_namespace
  | KParam -> t_parameter
  | KTest -> t_function

let is_capitalized name =
  String.length name > 0 && name.[0] >= 'A' && name.[0] <= 'Z'

let is_operator = function
  | T.Fat_arrow | T.Plus | T.Minus | T.Star | T.Slash | T.Percent | T.Amp
  | T.Pipe | T.Caret | T.Tilde | T.Bang | T.Shl | T.Shr | T.Amp_amp
  | T.Pipe_pipe | T.Eq | T.Eq_eq | T.Not_eq | T.Lt | T.Le | T.Gt | T.Ge
  | T.Plus_eq | T.Minus_eq | T.Star_eq | T.Slash_eq | T.Percent_eq | T.Amp_eq
  | T.Pipe_eq | T.Caret_eq | T.Shl_eq | T.Shr_eq | T.Plus_percent
  | T.Minus_percent | T.Star_percent | T.Plus_pipe | T.Minus_pipe | T.Star_pipe
  | T.Question ->
      true
  | T.LParen | T.RParen | T.LBracket | T.RBracket | T.LBrace | T.RBrace
  | T.Comma | T.Colon | T.Dot | T.Dot_question | T.Dot_dot | T.Dot_dot_eq
  | T.Ellipsis ->
      false

let full ~uri target text =
  let own = declarations ~uri target text in
  let local = locals ~uri target text in
  let all_own = own @ List.concat_map (fun d -> d.dchildren) own @ local in
  (* Declaration name spans, for the declaration modifier. *)
  let decl_at start =
    List.find_opt (fun d -> d.dspan.Span.start_off = start) all_own
  in
  let by_name name = List.find_opt (fun d -> d.dname = name) all_own in
  let aliases =
    List.filter_map
      (fun d -> if d.dkind = KModule then Some d.dname else None)
      own
  in
  let member_cache = Hashtbl.create 8 in
  let members_of alias =
    match Hashtbl.find_opt member_cache alias with
    | Some members -> members
    | None ->
        let members =
          Driver_lsp_resolve.module_members
            ~documents:[ (uri, text) ]
            ~uri target text alias
        in
        Hashtbl.replace member_cache alias members;
        members
  in
  let toks = Driver_lsp_scan.tokens target text in
  let arr = Array.of_list toks in
  let prev i = if i > 0 then Some arr.(i - 1) else None in
  let next i = if i + 1 < Array.length arr then Some arr.(i + 1) else None in
  let is_dot tok =
    match tok with Some { T.kind = T.Punct T.Dot; _ } -> true | _ -> false
  in
  let classify_ident i (tok : T.t) =
    let name = tok.lexeme in
    match decl_at tok.span.Span.start_off with
    | Some decl ->
        let mods =
          m_declaration
          lor match decl.dkind with KConst | KModule -> m_readonly | _ -> 0
        in
        let ty =
          match decl.dkind with
          | KFn when decl.dself <> None -> t_method
          | kind -> kind_type kind
        in
        (ty, mods)
    | None -> (
        if
          (name = "test" || name = "bench")
          &&
          match next i with
          | Some { T.kind = T.Literal T.String; _ } -> true
          | _ -> false
        then (t_keyword, 0)
        else if is_dot (prev i) then
          (* Member access: alias.member, Type.Variant, value.field. *)
          let receiver =
            match prev (i - 1) with
            | Some { T.kind = T.Ident; lexeme; _ } -> Some lexeme
            | _ -> None
          in
          let called =
            match next i with
            | Some { T.kind = T.Punct T.LParen; _ } -> true
            | _ -> false
          in
          match receiver with
          | Some alias when List.mem alias aliases -> (
              (* Module member: classify from the imported declaration
                 when it resolves, else by shape. *)
              match
                members_of alias |> List.find_opt (fun d -> d.dname = name)
              with
              | Some decl ->
                  ( kind_type decl.dkind,
                    match decl.dkind with KConst -> m_readonly | _ -> 0 )
              | None ->
                  if is_capitalized name then (t_type, 0)
                  else if called then (t_function, 0)
                  else (t_variable, m_readonly))
          | Some type_name when is_capitalized type_name -> (
              match by_name type_name with
              | Some decl
                when List.exists (fun c -> c.dname = name) decl.dchildren ->
                  let child =
                    List.find (fun c -> c.dname = name) decl.dchildren
                  in
                  (kind_type child.dkind, 0)
              | _ ->
                  if is_capitalized name then (t_enum_member, 0)
                  else if called then (t_method, 0)
                  else (t_property, 0))
          | _ -> if called then (t_method, 0) else (t_property, 0)
        else if List.mem name aliases then (t_namespace, m_readonly)
        else if is_builtin_type name then (t_type, 0)
        else
          match by_name name with
          | Some decl -> (
              let ty =
                match decl.dkind with
                | KFn when decl.dself <> None -> t_method
                | kind -> kind_type kind
              in
              ( ty,
                match decl.dkind with KConst | KModule -> m_readonly | _ -> 0 ))
          | None -> (
              if is_capitalized name then (t_type, 0)
              else
                match next i with
                | Some { T.kind = T.Punct T.LParen; _ } -> (t_function, 0)
                | _ -> (t_variable, 0)))
  in
  let token_sems =
    Array.to_list arr
    |> List.mapi (fun i (tok : T.t) ->
        let start = tok.span.Span.start_off in
        let stop = tok.span.end_off in
        match tok.kind with
        | T.Keyword _ ->
            Some { sstart = start; sstop = stop; stype = t_keyword; smods = 0 }
        | T.Literal (T.String | T.Raw_string | T.Fenced_string | T.Char) ->
            Some { sstart = start; sstop = stop; stype = t_string; smods = 0 }
        | T.Literal (T.Int | T.Float) ->
            Some { sstart = start; sstop = stop; stype = t_number; smods = 0 }
        | T.Doc_comment _ ->
            Some { sstart = start; sstop = stop; stype = t_comment; smods = 0 }
        | T.Intrinsic ->
            Some { sstart = start; sstop = stop; stype = t_function; smods = 0 }
        | T.Attribute_open ->
            Some { sstart = start; sstop = stop; stype = t_operator; smods = 0 }
        | T.Punct punct when is_operator punct ->
            Some { sstart = start; sstop = stop; stype = t_operator; smods = 0 }
        | T.Ident ->
            let ty, mods = classify_ident i tok in
            Some { sstart = start; sstop = stop; stype = ty; smods = mods }
        | T.Punct _ | T.Newline | T.Eof -> None)
    |> List.filter_map Fun.id
  in
  let comment_sems =
    Driver_lsp_scan.comments target text
    |> List.map (fun (start, stop) ->
        { sstart = start; sstop = stop; stype = t_comment; smods = 0 })
  in
  (* Split multi-line tokens at line boundaries: a semantic token may not
     span lines. Empty segments are dropped. *)
  let split_lines sem =
    let rec go start acc =
      if start >= sem.sstop then List.rev acc
      else
        let _, line_stop = Driver_lsp_pos.line_bounds text start in
        let stop = min sem.sstop line_stop in
        let acc =
          if stop > start then { sem with sstart = start; sstop = stop } :: acc
          else acc
        in
        go (stop + 1) acc
    in
    go sem.sstart []
  in
  let sems =
    token_sems @ comment_sems
    |> List.concat_map split_lines
    |> List.sort (fun a b -> compare a.sstart b.sstart)
    |> List.fold_left
         (fun acc sem ->
           match acc with
           | prev :: _ when sem.sstart < prev.sstop -> acc
           | _ -> sem :: acc)
         []
    |> List.rev
  in
  let data = ref [] in
  let prev_line = ref 0 in
  let prev_char = ref 0 in
  List.iter
    (fun sem ->
      let line, character = Driver_lsp_pos.position_of_offset text sem.sstart in
      let length = Driver_lsp_pos.utf16_length text sem.sstart sem.sstop in
      if length > 0 then (
        let delta_line = line - !prev_line in
        let delta_char =
          if delta_line = 0 then character - !prev_char else character
        in
        data :=
          JNum (float_of_int sem.smods)
          :: JNum (float_of_int sem.stype)
          :: JNum (float_of_int length)
          :: JNum (float_of_int delta_char)
          :: JNum (float_of_int delta_line)
          :: !data;
        prev_line := line;
        prev_char := character))
    sems;
  JObj [ ("data", JArr (List.rev !data)) ]
