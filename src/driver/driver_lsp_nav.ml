open Va_base
open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve

(* See driver_lsp_nav.mli for the contract and the VA mapping. *)

let location_json uri text start stop =
  JObj
    [ ("uri", JStr uri); ("range", Driver_lsp_pos.range_json text start stop) ]

let decl_location ~documents (decl : decl) =
  if decl.dspan = Span.dummy || decl.dsynthetic then None
  else
    match text_of_uri ~documents decl.duri with
    | Some text ->
        Some
          (location_json decl.duri text decl.dspan.Span.start_off
             decl.dspan.end_off)
    | None -> None

let target_decl ~roots ~documents ~target uri text offset =
  if Driver_lsp_intrinsics.at text offset <> None then None
  else
    match
      Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset
    with
    | Some { decl = Some decl; _ } -> Some decl
    | _ -> None

(* Follow an alias to the declaration behind it: a type alias to the
   type it names (through further aliases), and a binding whose
   initializer is a plain name chain naming a function, type, variant,
   or module. A binding that copies a value is not an alias and is
   not followed. [None] when the trail ends at a builtin or cannot be
   resolved. *)
let rec follow_alias ~roots ~documents ~target fuel (decl : decl) =
  if fuel <= 0 then Some decl
  else
    let decl_text =
      Option.value (text_of_uri ~documents decl.duri) ~default:""
    in
    match decl.dkind with
    | KType -> (
        match decl.dty with
        | Some path -> (
            match
              resolve_type_path ~roots ~documents ~uri:decl.duri target
                decl_text path
            with
            | Some next
              when not
                     (next.duri = decl.duri
                     && next.dspan.Span.start_off = decl.dspan.Span.start_off)
              ->
                follow_alias ~roots ~documents ~target (fuel - 1) next
            | _ -> None)
        | None -> None)
    | KConst | KVar -> (
        match decl.dinit with
        | Some (Init_name chain) -> (
            match
              resolve_chain ~roots ~documents ~uri:decl.duri
                ~at:decl.dspan.Span.start_off target decl_text chain
            with
            | Some next -> (
                match next.dkind with
                | KFn | KType | KStruct | KEnum | KVariant | KModule ->
                    if
                      next.duri = decl.duri
                      && next.dspan.Span.start_off = decl.dspan.Span.start_off
                    then Some decl
                    else follow_alias ~roots ~documents ~target (fuel - 1) next
                | KConst | KVar | KField | KParam | KTest -> Some decl)
            | None -> Some decl)
        | _ -> Some decl)
    | KFn | KStruct | KEnum | KField | KVariant | KModule | KParam | KTest ->
        Some decl

let module_location ~roots ~documents ~uri (decl : decl) =
  match decl.dimport with
  | Some literal -> (
      match module_text ~roots ~documents ~uri literal with
      | Some (dep_uri, dep_text) -> Some (location_json dep_uri dep_text 0 0)
      | None -> None)
  | None -> None

let declaration ~roots ~documents ~target uri text offset =
  match target_decl ~roots ~documents ~target uri text offset with
  | None -> JNull
  | Some decl -> (
      match follow_alias ~roots ~documents ~target 8 decl with
      | None -> JNull
      | Some followed -> (
          let location =
            match followed.dkind with
            | KModule ->
                module_location ~roots ~documents ~uri:decl.duri followed
            | _ -> decl_location ~documents followed
          in
          match location with Some location -> location | None -> JNull))

let contains haystack needle =
  let n = String.length haystack and m = String.length needle in
  let rec go i =
    i + m <= n && (String.sub haystack i m = needle || go (i + 1))
  in
  m > 0 && go 0

let same_decl (a : decl) (b : decl) =
  Driver_lsp_pos.normalize_path (path_of_uri a.duri)
  = Driver_lsp_pos.normalize_path (path_of_uri b.duri)
  && a.dspan.Span.start_off = b.dspan.Span.start_off
  && a.dname = b.dname

(* A vtable-shaped struct has function-typed fields: io.Reader,
   io.Writer, mem.Allocator. Its implementations are the functions
   that produce a value of it. VA declares no implementation relation,
   so this is a search, limited to the workspace candidates and the
   struct's own file, and each candidate's written return type must
   resolve to this exact struct. *)
let vtable_providers ~roots ~documents ~target uri (decl : decl) =
  let defining_path = Driver_lsp_pos.normalize_path (path_of_uri decl.duri) in
  let cursor_path = Driver_lsp_pos.normalize_path (path_of_uri uri) in
  let candidates =
    Driver_lsp_workspace.candidate_files ~roots ~documents ~defining_path
      ~cursor_path
  in
  candidates
  |> List.concat_map (fun (doc_uri, doc_text) ->
      declarations ~uri:doc_uri target doc_text
      |> List.filter_map (fun candidate ->
          match (candidate.dkind, candidate.dty) with
          | KFn, Some path -> (
              match
                resolve_type_path ~roots ~documents ~uri:doc_uri target doc_text
                  path
              with
              | Some resolved when same_decl resolved decl ->
                  decl_location ~documents candidate
              | _ -> None)
          | _ -> None))

let implementation ~roots ~documents ~target uri text offset =
  match target_decl ~roots ~documents ~target uri text offset with
  | None -> JNull
  | Some decl -> (
      let locations =
        match decl.dkind with
        | KType -> (
            match follow_alias ~roots ~documents ~target 8 decl with
            | Some concrete ->
                Option.to_list (decl_location ~documents concrete)
            | None -> [])
        | KVariant ->
            (* A variant or error member is implemented by its enum. *)
            let parent =
              Option.bind decl.dparent (fun parent ->
                  let decl_text =
                    Option.value (text_of_uri ~documents decl.duri) ~default:""
                  in
                  resolve_type_path ~roots ~documents ~uri:decl.duri target
                    decl_text [ parent ])
            in
            Option.to_list (Option.bind parent (decl_location ~documents))
        | KEnum ->
            (* An enum is implemented by its variants. *)
            List.filter_map (decl_location ~documents) decl.dchildren
        | KStruct
          when List.exists
                 (fun field -> contains field.ddetail "fn(")
                 decl.dchildren ->
            vtable_providers ~roots ~documents ~target uri decl
        | KFn
          when contains decl.ddetail "): type"
               || List.exists
                    (fun param -> contains param ": type")
                    decl.dparams ->
            (* A generic or type-function instantiation is implemented
               by its template declaration. *)
            Option.to_list (decl_location ~documents decl)
        | KFn | KStruct | KConst | KVar | KField | KModule | KParam | KTest ->
            []
      in
      match locations with [] -> JNull | _ -> JArr locations)

(* ---- Document links ---- *)

let find_substring text needle start stop =
  let m = String.length needle in
  let rec go i =
    if i + m > stop then None
    else if String.sub text i m = needle then Some i
    else go (i + 1)
  in
  if m = 0 then None else go start

let import_links ~roots ~documents ~target uri text =
  declarations ~uri target text
  |> List.filter_map (fun decl ->
      match decl.dimport with
      | None -> None
      | Some literal -> (
          match module_text ~roots ~documents ~uri literal with
          | None -> None (* A broken import gets no link. *)
          | Some (dep_uri, _) -> (
              let quoted = "\"" ^ literal ^ "\"" in
              match
                find_substring text quoted decl.dfull.Span.start_off
                  (min decl.dfull.end_off (String.length text))
              with
              | None -> None
              | Some at ->
                  Some
                    (JObj
                       [
                         ( "range",
                           Driver_lsp_pos.range_json text (at + 1)
                             (at + 1 + String.length literal) );
                         ("target", JStr dep_uri);
                         ("tooltip", JStr literal);
                       ]))))

let is_name_char c =
  (c >= 'a' && c <= 'z')
  || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9')
  || c = '_'

let valid_chain content =
  let parts = String.split_on_char '.' content in
  List.length parts >= 2
  && List.for_all
       (fun part ->
         String.length part > 0
         && (let c = part.[0] in
             (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_')
         && String.for_all is_name_char part)
       parts

let comment_links ~roots ~documents ~target uri text =
  let lines = String.split_on_char '\n' text in
  let _, links =
    List.fold_left
      (fun (line_start, acc) line ->
        let trimmed = String.trim line in
        let is_doc = String.starts_with ~prefix:"///" trimmed in
        let is_comment = String.starts_with ~prefix:"//" trimmed in
        let acc =
          if not is_comment then acc
          else
            let acc =
              (* URLs in comments, ending at whitespace or a closing
                 bracket or quote. *)
              let rec scan i acc =
                if i >= String.length line then acc
                else if
                  String.starts_with ~prefix:"https://"
                    (String.sub line i (String.length line - i))
                  || String.starts_with ~prefix:"http://"
                       (String.sub line i (String.length line - i))
                then
                  let rec stop j =
                    if j >= String.length line then j
                    else
                      match line.[j] with
                      | ' ' | '\t' | ')' | ']' | '>' | '"' | '\'' | '`' -> j
                      | _ -> stop (j + 1)
                  in
                  let j =
                    (* A sentence period after a URL is not part of it. *)
                    let rec trim j =
                      if j > i then
                        match line.[j - 1] with
                        | '.' | ',' | ';' | ':' -> trim (j - 1)
                        | _ -> j
                      else j
                    in
                    trim (stop i)
                  in
                  let url = String.sub line i (j - i) in
                  let link =
                    JObj
                      [
                        ( "range",
                          Driver_lsp_pos.range_json text (line_start + i)
                            (line_start + j) );
                        ("target", JStr url);
                        ("tooltip", JStr url);
                      ]
                  in
                  scan j (link :: acc)
                else scan (i + 1) acc
              in
              scan 0 acc
            in
            if not is_doc then acc
            else
              (* Dotted names in backticks in a doc comment, when they
                 resolve to a real declaration from this file. *)
              let rec scan i acc =
                if i >= String.length line then acc
                else if line.[i] = '`' then
                  match String.index_from_opt line (i + 1) '`' with
                  | None -> acc
                  | Some close ->
                      let content = String.sub line (i + 1) (close - i - 1) in
                      let acc =
                        if not (valid_chain content) then acc
                        else
                          let chain = String.split_on_char '.' content in
                          match
                            resolve_chain ~roots ~documents ~uri
                              ~at:(line_start + i) target text chain
                          with
                          | Some decl
                            when decl.dspan <> Span.dummy && not decl.dsynthetic
                            -> (
                              match text_of_uri ~documents decl.duri with
                              | None -> acc
                              | Some decl_text ->
                                  let line_no, _ =
                                    Driver_lsp_pos.position_of_offset decl_text
                                      decl.dspan.Span.start_off
                                  in
                                  let link =
                                    JObj
                                      [
                                        ( "range",
                                          Driver_lsp_pos.range_json text
                                            (line_start + i + 1)
                                            (line_start + close) );
                                        ( "target",
                                          JStr
                                            (decl.duri ^ "#"
                                            ^ string_of_int (line_no + 1)) );
                                        ("tooltip", JStr decl.ddetail);
                                      ]
                                  in
                                  link :: acc)
                          | _ -> acc
                      in
                      scan (close + 1) acc
                else scan (i + 1) acc
              in
              scan 0 acc
        in
        (line_start + String.length line + 1, acc))
      (0, []) lines
  in
  List.rev links

let document_links ~roots ~documents ~target uri text =
  JArr
    (import_links ~roots ~documents ~target uri text
    @ comment_links ~roots ~documents ~target uri text)
