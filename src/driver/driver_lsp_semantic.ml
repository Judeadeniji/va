open Va_base
open Driver_lsp_json
open Driver_lsp_decls
module T = Va_syntax.Token

(* The legend keeps the original order (clients and tests index into
   it); new types and modifiers are appended. Keyword, string, number,
   comment, and operator stay in the legend for compatibility but are
   no longer emitted: the TextMate grammar distinguishes control
   keywords from declaration keywords and modifiers, highlights string
   escapes and placeholders, and styles doc comments, all of which a
   single semantic type per token would flatten. Semantic tokens are
   for identifiers, where the server knows more than the grammar. *)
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
    "typeParameter";
    "decorator";
    "macro";
    "label";
  ]

let token_modifiers = [ "declaration"; "readonly"; "defaultLibrary" ]

let legend_json =
  JObj
    [
      ("tokenTypes", JArr (List.map (fun s -> JStr s) token_types));
      ("tokenModifiers", JArr (List.map (fun s -> JStr s) token_modifiers));
    ]

(* Indexes into [token_types]. *)
let t_type = 1
let t_struct = 2
let t_enum = 3
let t_function = 4
let t_method = 5
let t_variable = 6
let t_parameter = 7
let t_property = 8
let t_enum_member = 9
let t_namespace = 14
let t_type_parameter = 15
let t_decorator = 16
let t_macro = 17
let t_label = 18
let m_declaration = 1
let m_readonly = 2
let m_default_library = 4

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

(* A parameter annotated [type] is a type parameter: [fn List(T: type)]
   declares [T] as a type, and uses of [T] are type uses. *)
let is_type_param decl = decl.dkind = KParam && decl.dty = Some [ "type" ]

(* A function with a [self] parameter is a method, even when a type
   parameter comes first: [fn push(T: type, self: *List(T), ...)]. *)
let has_self decl =
  decl.dself <> None
  || List.exists
       (fun p -> p = "self" || String.starts_with ~prefix:"self:" p)
       decl.dparams

let decl_type ~declaration decl =
  match decl.dkind with
  | KFn when declaration && has_self decl -> t_method
  | KParam when is_type_param decl -> t_type_parameter
  | kind -> kind_type kind

(* Readonly marks bindings that cannot be reassigned: constants,
   import aliases, and enum variants. DefaultLibrary marks
   declarations that live in the standard library tree, so a member
   reached through an import alias colors like the builtins do.
   There is no static or deprecated modifier: VA has no static
   members, and declaration records do not carry deprecation yet, so
   advertising either would be a guess. *)
(* Whether a declaration lives in the standard library tree, cached
   per uri: this was a path decode and split for every token. *)
let stdlib_uri_cache = Hashtbl.create 32

let is_stdlib_uri uri =
  match Hashtbl.find_opt stdlib_uri_cache uri with
  | Some answer -> answer
  | None ->
      let answer =
        Driver_lsp_pos.path_of_uri uri
        |> String.split_on_char '/' |> List.mem "stdlib"
      in
      if Hashtbl.length stdlib_uri_cache > 512 then
        Hashtbl.clear stdlib_uri_cache;
      Hashtbl.replace stdlib_uri_cache uri answer;
      answer

let decl_mods ~declaration decl =
  (if declaration then m_declaration else 0)
  lor (match decl.dkind with
    | KConst | KModule | KVariant -> m_readonly
    | _ -> 0)
  lor if is_stdlib_uri decl.duri then m_default_library else 0

let is_capitalized name =
  String.length name > 0 && name.[0] >= 'A' && name.[0] <= 'Z'

let is_all_caps name =
  String.length name >= 2
  && is_capitalized name
  && String.for_all
       (fun c -> (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_')
       name

let tokens_of ~uri target text =
  let own = declarations ~uri target text in
  let local = locals ~uri target text in
  let children = List.concat_map (fun d -> d.dchildren) own in
  let all_own = own @ children @ local in
  (* Indexes built once per request. The linear scans they replace
     ran per identifier token, so classification was quadratic in
     the number of declarations and locals. First declaration wins,
     matching the previous [List.find_opt] order. *)
  let decl_by_start = Hashtbl.create 256 in
  List.iter
    (fun d ->
      if not (Hashtbl.mem decl_by_start d.dspan.Span.start_off) then
        Hashtbl.replace decl_by_start d.dspan.Span.start_off d)
    all_own;
  let decl_at start = Hashtbl.find_opt decl_by_start start in
  let own_by_name = Hashtbl.create 64 in
  List.iter
    (fun d ->
      if not (Hashtbl.mem own_by_name d.dname) then
        Hashtbl.replace own_by_name d.dname d)
    own;
  let variant_names = Hashtbl.create 32 in
  List.iter
    (fun d ->
      if d.dkind = KVariant then Hashtbl.replace variant_names d.dname ())
    children;
  let locals_by_name = Hashtbl.create 64 in
  List.iter
    (fun d ->
      let existing =
        Option.value (Hashtbl.find_opt locals_by_name d.dname) ~default:[]
      in
      Hashtbl.replace locals_by_name d.dname (d :: existing))
    local;
  let aliases =
    List.filter_map
      (fun d -> if d.dkind = KModule then Some d.dname else None)
      own
  in
  let member_cache = Hashtbl.create 8 in
  let member_named alias name =
    let by_name =
      match Hashtbl.find_opt member_cache alias with
      | Some by_name -> by_name
      | None ->
          let by_name = Hashtbl.create 64 in
          Driver_lsp_resolve.module_members
            ~documents:[ (uri, text) ]
            ~uri target text alias
          |> List.iter (fun d ->
              if not (Hashtbl.mem by_name d.dname) then
                Hashtbl.replace by_name d.dname d);
          Hashtbl.replace member_cache alias by_name;
          by_name
    in
    Hashtbl.find_opt by_name name
  in
  let toks = Driver_lsp_scan.tokens target text in
  let arr = Array.of_list toks in
  let prev i = if i > 0 then Some arr.(i - 1) else None in
  let next i = if i + 1 < Array.length arr then Some arr.(i + 1) else None in
  let is_punct punct tok =
    match tok with Some { T.kind = T.Punct p; _ } -> p = punct | _ -> false
  in
  (* Identifiers inside #[...] are attribute names. *)
  let in_attribute =
    let flags = Array.make (Array.length arr) false in
    let depth = ref 0 in
    Array.iteri
      (fun i (tok : T.t) ->
        (match tok.kind with
        | T.Attribute_open -> depth := 1
        | T.Punct T.LBracket when !depth > 0 -> incr depth
        | T.Punct T.RBracket when !depth > 0 -> decr depth
        | _ -> ());
        flags.(i) <- !depth > 0)
      arr;
    flags
  in
  (* Identifiers before a colon inside fn(...) are parameters of a
     function type, not fields: [hash: fn(k: K): u64]. *)
  let in_fn_params =
    let flags = Array.make (Array.length arr) false in
    let stack = ref [] in
    Array.iteri
      (fun i (tok : T.t) ->
        (match tok.kind with
        | T.Punct T.LParen ->
            let is_fn =
              match prev i with
              | Some { T.kind = T.Keyword T.Fn; _ } -> true
              | _ -> (
                  match (prev i, prev (i - 1)) with
                  | ( Some { T.kind = T.Ident; _ },
                      Some { T.kind = T.Keyword T.Fn; _ } ) ->
                      true
                  | _ -> false)
            in
            stack := is_fn :: !stack
        | T.Punct T.RParen -> (
            match !stack with _ :: rest -> stack := rest | [] -> ())
        | _ -> ());
        flags.(i) <- (match !stack with top :: _ -> top | [] -> false))
      arr;
    flags
  in
  (* A local or parameter only classifies uses inside its enclosing
     top-level item and after its declaration; the nearest preceding
     binding wins, so a local shadows a top-level name and a field of
     some struct never captures a plain identifier. *)
  (* The top-level item containing an offset, from declaration spans.
     A local binding's [dfull] is only its own statement, so scope is
     bounded by the enclosing item instead. *)
  (* Top-level items are in source order and do not overlap, so the
     enclosing item is the last one starting at or before [offset]. *)
  let own_arr = Array.of_list own in
  let top_item_start offset =
    let lo = ref (-1) and hi = ref (Array.length own_arr - 1) in
    while !lo < !hi do
      let mid = (!lo + !hi + 1) / 2 in
      if own_arr.(mid).dfull.Span.start_off <= offset then lo := mid
      else hi := mid - 1
    done;
    if !lo < 0 then None
    else
      let d = own_arr.(!lo) in
      if offset < d.dfull.Span.end_off then Some d.dfull.Span.start_off
      else None
  in
  let scoped_local name offset =
    Option.value (Hashtbl.find_opt locals_by_name name) ~default:[]
    |> List.filter (fun d ->
        d.dname = name
        && d.dspan.Span.start_off < offset
        &&
        match
          (top_item_start d.dspan.Span.start_off, top_item_start offset)
        with
        | Some decl_item, Some use_item -> decl_item = use_item
        | _ -> d.dfull.Span.start_off <= offset && offset < d.dfull.Span.end_off)
    |> List.fold_left
         (fun best d ->
           match best with
           | Some b when b.dspan.Span.start_off >= d.dspan.Span.start_off ->
               best
           | _ -> Some d)
         None
  in
  let classify_ident i (tok : T.t) =
    let name = tok.lexeme in
    let offset = tok.span.Span.start_off in
    let called = is_punct T.LParen (next i) in
    if name = "self" || name = "unreachable" then
      (* The grammar scopes these as variable.language and
         keyword.control.exception; a semantic token would flatten
         them to parameter or variable. *)
      None
    else if
      (name = "test" || name = "bench")
      &&
      match next i with
      | Some { T.kind = T.Literal T.String; _ } -> true
      | _ -> false
    then None
    else
      match decl_at offset with
      | Some decl ->
          Some
            (decl_type ~declaration:true decl, decl_mods ~declaration:true decl)
      | None -> (
          if in_attribute.(i) then Some (t_decorator, 0)
          else if
            (* :label, where the colon does not follow a name, closing
               paren, or closing bracket as an annotation colon does. *)
            is_punct T.Colon (prev i)
            &&
            match prev (i - 1) with
            | Some { T.kind = T.Ident | T.Punct (T.RParen | T.RBracket); _ } ->
                false
            | _ -> true
          then Some (t_label, 0)
          else if is_punct T.Dot (prev i) then
            (* Member access: alias.member, Type.Variant, value.field,
               or the .Variant shorthand. *)
            let receiver =
              match prev (i - 1) with
              | Some { T.kind = T.Ident; lexeme; _ } -> Some lexeme
              | _ -> None
            in
            Some
              (match receiver with
              | Some alias when List.mem alias aliases -> (
                  match member_named alias name with
                  | Some decl ->
                      ( decl_type ~declaration:false decl,
                        decl_mods ~declaration:false decl )
                  | None ->
                      if is_all_caps name then (t_variable, m_readonly)
                      else if is_capitalized name then (t_type, 0)
                      else if called then (t_function, 0)
                      else (t_variable, m_readonly))
              | Some type_name when is_capitalized type_name -> (
                  match Hashtbl.find_opt own_by_name type_name with
                  | Some decl
                    when List.exists (fun c -> c.dname = name) decl.dchildren ->
                      let child =
                        List.find (fun c -> c.dname = name) decl.dchildren
                      in
                      (kind_type child.dkind, decl_mods ~declaration:false child)
                  | _ ->
                      if is_capitalized name then (t_enum_member, 0)
                      else if called then (t_method, 0)
                      else (t_property, 0))
              | _ ->
                  (* [.Green] and the shorthand payload constructor
                     [.Circle(radius: 1.0)] are enum members, called
                     or not; a lowercase member call is a method. *)
                  if is_capitalized name then (t_enum_member, m_readonly)
                  else if called then (t_method, 0)
                  else (t_property, 0))
          else
            match scoped_local name offset with
            | Some decl ->
                Some
                  ( decl_type ~declaration:false decl,
                    decl_mods ~declaration:false decl )
            | None -> (
                match Hashtbl.find_opt own_by_name name with
                | Some decl ->
                    Some
                      ( decl_type ~declaration:false decl,
                        decl_mods ~declaration:false decl )
                | None ->
                    if is_builtin_type name then Some (t_type, m_default_library)
                    else if
                      (name = "panic" || name = "assert"
                     || name = "debug_assert")
                      && called
                    then Some (t_function, m_default_library)
                    else if
                      is_capitalized name && Hashtbl.mem variant_names name
                    then Some (t_enum_member, m_readonly)
                    else if
                      is_punct T.Colon (next i)
                      && in_fn_params.(i)
                      && (is_punct T.LParen (prev i)
                         || is_punct T.Comma (prev i))
                    then
                      if
                        is_capitalized name
                        &&
                        match next (i + 1) with
                        | Some { T.kind = T.Keyword T.Type; _ } -> true
                        | _ -> false
                      then Some (t_type_parameter, m_declaration)
                      else Some (t_parameter, m_declaration)
                    else if
                      (* Struct literal field or named argument:
                         { x: 0 }, f(x: 1). *)
                      is_punct T.Colon (next i)
                      && (is_punct T.LBrace (prev i)
                         || is_punct T.Comma (prev i)
                         || is_punct T.LParen (prev i))
                    then Some (t_property, 0)
                    else if is_all_caps name then Some (t_variable, m_readonly)
                    else if is_capitalized name then Some (t_type, 0)
                    else if called then Some (t_function, 0)
                    else Some (t_variable, 0)))
  in
  let sems =
    Array.to_list arr
    |> List.mapi (fun i (tok : T.t) ->
        let start = tok.span.Span.start_off in
        let stop = tok.span.end_off in
        match tok.kind with
        | T.Intrinsic ->
            (* Intrinsics are compiler directives, not ordinary calls:
               the macro type is what themes color apart from
               functions. Every @name gets it, known or not. *)
            Some
              {
                sstart = start;
                sstop = stop;
                stype = t_macro;
                smods = m_default_library;
              }
        | T.Ident -> (
            match classify_ident i tok with
            | Some (ty, mods) ->
                Some { sstart = start; sstop = stop; stype = ty; smods = mods }
            | None -> None)
        | T.Literal T.Int when is_punct T.Dot (prev i) ->
            (* A tuple index ([pair.0]) is a member, not a number. *)
            Some { sstart = start; sstop = stop; stype = t_property; smods = 0 }
        | T.Keyword _ | T.Literal _ | T.Doc_comment _ | T.Attribute_open
        | T.Punct _ | T.Newline | T.Eof ->
            None)
    |> List.filter_map Fun.id
    |> List.sort (fun a b -> compare a.sstart b.sstart)
    |> List.fold_left
         (fun acc sem ->
           match acc with
           | prev :: _ when sem.sstart < prev.sstop -> acc
           | _ -> sem :: acc)
         []
    |> List.rev
  in
  sems

(* Delta encoding shared by full and range responses. The first
   token encodes its absolute line and column, which is what the
   reference client expects for both: it passes the array through
   unchanged, and the editor reads line deltas from the document
   start even for a range response. *)
let encode text sems =
  let index = Driver_lsp_pos.line_index_of_text text in
  let data = ref [] in
  let prev_line = ref 0 in
  let prev_char = ref 0 in
  List.iter
    (fun sem ->
      let line, character =
        Driver_lsp_pos.position_of_offset_indexed index sem.sstart
      in
      let length = Driver_lsp_pos.utf16_length text sem.sstart sem.sstop in
      if length > 0 then (
        let delta_line = line - !prev_line in
        let delta_char =
          if delta_line = 0 then character - !prev_char else character
        in
        data :=
          sem.smods :: sem.stype :: length :: delta_char :: delta_line :: !data;
        prev_line := line;
        prev_char := character))
    sems;
  List.rev !data

let data_json data = JArr (List.map (fun n -> JNum (float_of_int n)) data)

(* The last full response per document, so a delta request can be
   answered as an edit on the integer array the client already has.
   One entry per open document is enough: the protocol only ever
   names the most recent result id. *)
type cache = {
  entries : (string * (string * int list)) list ref;
  counter : int ref;
}

let create_cache () = { entries = ref []; counter = ref 0 }
let forget cache ~uri = cache.entries := List.remove_assoc uri !(cache.entries)

let remember cache ~uri data =
  incr cache.counter;
  let result_id = string_of_int !(cache.counter) in
  let entries =
    (uri, (result_id, data)) :: List.remove_assoc uri !(cache.entries)
  in
  (* One entry per open document is the design; cap the list so a
     session that opens and closes many files cannot retain every
     token array it ever produced. The oldest entries go first: a
     delta request naming one falls back to the full array. *)
  let rec take n = function
    | [] -> []
    | _ when n <= 0 -> []
    | x :: xs -> x :: take (n - 1) xs
  in
  cache.entries := take 64 entries;
  result_id

let full cache ~uri target text =
  let data = encode text (tokens_of ~uri target text) in
  let result_id = remember cache ~uri data in
  JObj [ ("resultId", JStr result_id); ("data", data_json data) ]

let range ~uri target text (range_start, range_stop) =
  let sems =
    tokens_of ~uri target text
    |> List.filter (fun sem ->
        if range_start = range_stop then
          sem.sstart <= range_start && range_start < sem.sstop
        else sem.sstart < range_stop && range_start < sem.sstop)
  in
  JObj [ ("data", data_json (encode text sems)) ]

(* One edit covering the changed middle of the array: common prefix
   and suffix stay, everything between is replaced. Applying it to
   the previous data yields exactly the new full data. *)
let delta_edit previous next =
  let prev = Array.of_list previous and nxt = Array.of_list next in
  let n = Array.length prev and m = Array.length nxt in
  let prefix = ref 0 in
  while !prefix < n && !prefix < m && prev.(!prefix) = nxt.(!prefix) do
    incr prefix
  done;
  let suffix = ref 0 in
  while
    !suffix < n - !prefix
    && !suffix < m - !prefix
    && prev.(n - 1 - !suffix) = nxt.(m - 1 - !suffix)
  do
    incr suffix
  done;
  let insert = Array.sub nxt !prefix (m - !suffix - !prefix) |> Array.to_list in
  JObj
    [
      ("start", JNum (float_of_int !prefix));
      ("deleteCount", JNum (float_of_int (n - !suffix - !prefix)));
      ("data", data_json insert);
    ]

let full_delta cache ~uri ~previous_result_id target text =
  let data = encode text (tokens_of ~uri target text) in
  match List.assoc_opt uri !(cache.entries) with
  | Some (result_id, previous) when result_id = previous_result_id ->
      let edits =
        if previous = data then [] else [ delta_edit previous data ]
      in
      let result_id = remember cache ~uri data in
      JObj [ ("resultId", JStr result_id); ("edits", JArr edits) ]
  | _ ->
      (* Unknown or stale id: answer with the full array, which the
         protocol allows and the client handles by replacing. *)
      let result_id = remember cache ~uri data in
      JObj [ ("resultId", JStr result_id); ("data", data_json data) ]
