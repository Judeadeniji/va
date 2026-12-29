open Va_base
open Driver_lsp_json
open Driver_lsp_decls

(* Code lenses. Run, test, and bench lenses are cheap and carry
   their command up front. Reference lenses name their declaration
   in [data] and leave the count to [resolve]: the verified
   workspace search behind a count is the expensive part, and the
   editor only resolves lenses it is about to show.

   The test and bench runner filters by substring or tag
   ([va test --filter TEXT]), so a lens that filters by the full
   block name can still pull in a neighbour whose name contains it,
   a duplicate name, or a block tagged with that text. The title
   says how many blocks the filter will actually run, counted with
   the runner's own case list, and a block the runner cannot see at
   all gets no lens rather than one that runs nothing. *)

type cache = { mutable entries : (string * json) list }

let create () = { entries = [] }
let invalidate cache = cache.entries <- []

let command title name arguments =
  JObj
    [
      ("title", JStr title);
      ("command", JStr name);
      ("arguments", JArr arguments);
    ]

let lens text (decl : decl) kind command_opt =
  let base =
    [
      ( "range",
        Driver_lsp_pos.range_json text decl.dspan.Span.start_off
          decl.dspan.end_off );
      ( "data",
        JObj
          [
            ("vaLens", JStr kind);
            ("uri", JStr decl.duri);
            ("name", JStr decl.dname);
            ("start", JNum (float_of_int decl.dspan.Span.start_off));
          ] );
    ]
  in
  JObj
    (match command_opt with
    | Some cmd -> base @ [ ("command", cmd) ]
    | None -> base)

let contains haystack needle =
  let n = String.length haystack and m = String.length needle in
  let rec go i =
    i + m <= n && (String.sub haystack i m = needle || go (i + 1))
  in
  m > 0 && go 0

(* How many blocks of this kind [va test --filter name] would run,
   and whether this block is one the runner can see. *)
let filter_matches text kind name =
  let cases = Driver_cases_parse.test_items text in
  let visible = List.exists (fun (k, n, _) -> k = kind && n = name) cases in
  let count =
    List.fold_left
      (fun acc (k, n, tags) ->
        if k = kind && (contains n name || List.mem name tags) then acc + 1
        else acc)
      0 cases
  in
  (visible, count)

let reference_kinds = [ KFn; KStruct; KEnum; KType; KConst; KVar; KVariant ]

let lenses ~documents:_ ~target uri text =
  let decls = declarations ~uri target text in
  let top_level =
    List.concat_map
      (fun (decl : decl) ->
        let run_lens =
          match decl.dkind with
          | KFn when decl.dname = "main" ->
              [
                lens text decl "run"
                  (Some (command "Run" "va.runFile" [ JStr uri ]));
              ]
          | KTest ->
              let bench = String.starts_with ~prefix:"bench " decl.ddetail in
              let kind = if bench then "bench" else "test" in
              let visible, count = filter_matches text kind decl.dname in
              if not visible then []
              else
                let noun =
                  if bench then if count = 1 then "bench" else "benches"
                  else if count = 1 then "test"
                  else "tests"
                in
                let title =
                  if count <= 1 then "Run " ^ noun
                  else
                    Printf.sprintf "Run %d %s matching \"%s\"" count noun
                      decl.dname
                in
                [
                  lens text decl kind
                    (Some
                       (command title
                          (if bench then "va.runBench" else "va.runTest")
                          [ JStr uri; JStr decl.dname ]));
                ]
          | _ -> []
        in
        let reference_lens (d : decl) =
          if
            List.mem d.dkind reference_kinds
            && (not (d.dkind = KFn && d.dname = "main"))
            && d.dspan <> Span.dummy
          then [ lens text d "references" None ]
          else []
        in
        run_lens @ reference_lens decl
        @ List.concat_map reference_lens decl.dchildren)
      decls
  in
  top_level

let find_decl ~documents ~target uri name start =
  match Driver_lsp_resolve.text_of_uri ~documents uri with
  | None -> None
  | Some text ->
      let rec with_children decls =
        List.concat_map (fun d -> d :: with_children d.dchildren) decls
      in
      with_children (declarations ~uri target text)
      |> List.find_opt (fun (d : decl) ->
          d.dname = name && d.dspan.Span.start_off = start)
      |> Option.map (fun decl -> (text, decl))

let reference_command ~roots ~documents ~target uri name start =
  match find_decl ~documents ~target uri name start with
  | None ->
      command "0 references" "va.showReferences"
        [
          JStr uri;
          JObj [ ("line", JNum 0.0); ("character", JNum 0.0) ];
          JArr [];
        ]
  | Some (text, decl) ->
      let info =
        {
          Driver_lsp_refs.word = decl.dname;
          word_span = (decl.dspan.Span.start_off, decl.dspan.end_off);
          decl = Some decl;
          definition_only = false;
        }
      in
      let occurrences =
        Driver_lsp_refs.occurrences_of ~roots ~documents ~target uri text info
      in
      let locations =
        Driver_lsp_refs.locations_json ~include_declaration:false info
          occurrences
      in
      let count =
        match locations with JArr items -> List.length items | _ -> 0
      in
      let title =
        if count = 1 then "1 reference"
        else Printf.sprintf "%d references" count
      in
      command title "va.showReferences"
        [
          JStr uri;
          Driver_lsp_pos.position_json text decl.dspan.Span.start_off;
          locations;
        ]

let resolve cache ~roots ~documents ~target lens_json =
  match field "command" lens_json with
  | Some _ -> lens_json
  | None -> (
      let data = Option.value (field "data" lens_json) ~default:JNull in
      let kind =
        Option.value (Option.bind (field "vaLens" data) as_string) ~default:""
      in
      if kind <> "references" then lens_json
      else
        let uri =
          Option.value (Option.bind (field "uri" data) as_string) ~default:""
        in
        let name =
          Option.value (Option.bind (field "name" data) as_string) ~default:""
        in
        let start =
          Option.value (Option.bind (field "start" data) as_int) ~default:(-1)
        in
        let key = Printf.sprintf "%s\n%d\n%s" uri start name in
        let cmd =
          match List.assoc_opt key cache.entries with
          | Some cmd -> cmd
          | None ->
              let cmd =
                reference_command ~roots ~documents ~target uri name start
              in
              cache.entries <- (key, cmd) :: cache.entries;
              cmd
        in
        match lens_json with
        | JObj fields -> JObj (fields @ [ ("command", cmd) ])
        | other -> other)
