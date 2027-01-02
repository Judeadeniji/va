open Va_base
open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve

(* Rename and reference targets, occurrence search across the whole
   workspace, and the organize-imports code action.

   Occurrence search is verified, not textual. Candidate files come
   from Driver_lsp_workspace (workspace roots, the package manifest,
   open buffers), so files the editor does not have open are searched
   too. Every candidate token with the target name is then checked:
   bare uses in the defining file through lexical scope analysis
   (Driver_lsp_scope), which keeps shadowed bindings and format
   placeholders honest, and member, field, variant, and named argument
   names through the same resolver that powers go-to-definition, which
   keeps same-named members of other types out. A token counts only
   when it resolves to the exact declaration being renamed. *)

type target_info = {
  word : string;
  word_span : int * int;
  decl : decl option;
  definition_only : bool;
}

let target_at ?(roots = []) ~documents ~target uri text offset =
  match Driver_lsp_pos.word_at text offset with
  | None -> None
  | Some (word, start, stop) -> (
      (* A bare use resolves through lexical scope, not the chain
         resolver: after an inner block shadows a name, the chain
         resolver would attribute an outer use to the shadow. Scope
         analysis also covers format placeholders, which are uses of
         the binding they name. *)
      let scoped =
        Driver_lsp_scope.uses target text
        |> List.find_opt (fun use_ ->
            use_.Driver_lsp_scope.uspan = (start, stop))
      in
      match scoped with
      | Some use_ ->
          let decl =
            match use_.Driver_lsp_scope.ubinding with
            | None -> None
            | Some (bind_start, bind_stop) ->
                let rec with_children decls =
                  List.concat_map
                    (fun d -> d :: with_children d.dchildren)
                    decls
                in
                with_children (declarations ~uri target text)
                @ locals ~uri target text
                |> List.find_opt (fun d ->
                    d.dspan.Span.start_off = bind_start
                    && d.dspan.end_off = bind_stop)
          in
          Some
            { word; word_span = (start, stop); decl; definition_only = false }
      | None ->
          let resolved =
            Driver_lsp_at.resolve_at_detailed ~roots ~documents ~uri target text
              offset
          in
          Some
            {
              word;
              word_span = (start, stop);
              decl = Option.map (fun r -> r.Driver_lsp_at.decl) resolved;
              definition_only =
                (match resolved with
                | Some r -> r.Driver_lsp_at.definition_only
                | None -> false);
            })

type replacement =
  | Plain
  | Field_shorthand
      (** [Point { x }] when the field is renamed: expand to [Point { new: x }]
          so the local keeps its name. *)
  | Binding_shorthand
      (** [Point { x }] or [case Point { x }] when the local or binding is
          renamed: expand to [Point { x: new }] so the field keeps its name. *)

type occurrence = {
  ouri : string;
  otext : string;
  ospan : int * int;
  oreplacement : replacement;
}

let replacement_text replacement ~old ~new_name =
  match replacement with
  | Plain -> new_name
  | Field_shorthand -> new_name ^ ": " ^ old
  | Binding_shorthand -> old ^ ": " ^ new_name

let normalize = Driver_lsp_pos.normalize_path

let same_decl defining_path (decl : decl) (candidate : decl) =
  normalize (path_of_uri candidate.duri) = defining_path
  && candidate.dspan.Span.start_off = decl.dspan.Span.start_off
  && candidate.dname = decl.dname

let contains_word text word =
  let n = String.length text and m = String.length word in
  let rec go i = i + m <= n && (String.sub text i m = word || go (i + 1)) in
  m > 0 && go 0

(* In a file other than the defining one, a name from that file can
   only appear qualified ([alias.name], [value.field], [.Variant]),
   as a field or named argument name ([name: value]), as record
   shorthand ([Point { name }]), or as the field argument of
   [@offset_of]. Bare tokens in other files are their own locals and
   top-level names, so they are not worth resolving. *)
let plausible_shape text (start, stop) =
  let rec prev i =
    if i < 0 then None
    else if text.[i] = ' ' || text.[i] = '\t' then prev (i - 1)
    else Some text.[i]
  in
  let rec next i =
    if i >= String.length text then None
    else if text.[i] = ' ' || text.[i] = '\t' then next (i + 1)
    else Some text.[i]
  in
  match (prev (start - 1), next stop) with
  | Some '.', _ -> true
  | _, Some ':' -> true
  | Some ('{' | ','), Some ('}' | ',') -> true
  | Some ',', _ ->
      (* [@offset_of(Point, name)]: the only bare member name. *)
      let line_start, _ = Driver_lsp_pos.line_bounds text start in
      let before = String.sub text line_start (start - line_start) in
      let needle = "@offset_of(" in
      let rec find i =
        i + String.length needle <= String.length before
        && (String.sub before i (String.length needle) = needle || find (i + 1))
      in
      find 0
  | _ -> false

(* Spans of finisher names in #[must_consume(using = [...])] lists in
   the defining file that name this declaration: the annotated type
   is the method's owner, receiver, or first parameter type. The
   chain resolver does not resolve attribute names, so rename and
   references add these explicitly, or renaming a finisher would
   leave the attribute naming a method that no longer exists. *)
let must_consume_using_spans target text (decl : decl) =
  match decl.dfinisher_for with
  | None -> []
  | Some type_name ->
      let file, _ = Va_syntax.Parser.parse_file_recover target text in
      let module A = Va_syntax.Ast in
      List.concat_map
        (fun (item : A.item) ->
          let annotated_name =
            match item.idesc with
            | A.Item_struct st -> Some st.sname.name
            | A.Item_enum e -> Some e.ename.name
            | A.Item_fn f -> Some f.fname.name
            | _ -> None
          in
          if annotated_name <> Some type_name then []
          else
            List.concat_map
              (fun (attr : A.attribute) ->
                if attr.aname.name <> "must_consume" then []
                else
                  match (attr.aargs, attr.anamed) with
                  | [], [ (key, value) ] when key.name = "using" -> (
                      match value.edesc with
                      | A.Expr_list elems ->
                          List.filter_map
                            (fun (e : A.expr) ->
                              match e.edesc with
                              | A.Expr_name [ id ] when id.name = decl.dname ->
                                  Some
                                    (id.nspan.Span.start_off, id.nspan.end_off)
                              | _ -> None)
                            elems
                      | _ -> [])
                  | _ -> [])
              item.iattrs)
        file.fitems

let occurrences_of ?(roots = []) ~documents ~target uri text info =
  match info.decl with
  | None ->
      (* Unresolved name: references fall back to the same word in this
         file, which is all that can honestly be said. Rename is
         refused for these before it gets here. *)
      Driver_lsp_scan.bare_occurrences target text info.word
      |> List.map (fun span ->
          { ouri = uri; otext = text; ospan = span; oreplacement = Plain })
  | Some decl ->
      let defining_path = normalize (path_of_uri decl.duri) in
      let cursor_path = normalize (path_of_uri uri) in
      let defining_text =
        match text_of_uri ~documents decl.duri with
        | Some defining_text -> defining_text
        | None -> text
      in
      let is_top_level =
        declarations ~uri:decl.duri target defining_text
        |> List.exists (fun top ->
            top.dname = decl.dname
            && top.dspan.Span.start_off = decl.dspan.Span.start_off)
      in
      (* A local binding cannot be named from another file. A parameter
         can, through a named argument, so parameters search the
         workspace like top-level names do. *)
      let local_only =
        (decl.dkind = KVar || decl.dkind = KConst) && not is_top_level
      in
      let candidates =
        if local_only then [ (decl.duri, defining_text) ]
        else
          Driver_lsp_workspace.candidate_files ~roots ~documents ~defining_path
            ~cursor_path
      in
      let decl_span = (decl.dspan.Span.start_off, decl.dspan.end_off) in
      let in_file ~roots doc_uri doc_text =
        let is_defining = normalize (path_of_uri doc_uri) = defining_path in
        if not (contains_word doc_text decl.dname) then []
        else
          let scope_uses =
            if is_defining then Driver_lsp_scope.uses target doc_text else []
          in
          (* Shorthand analysis parses and walks the file twice. It
             only matters in the defining file, where a shorthand can
             be the binding itself, and for field targets, where a
             shorthand in any file can name the field. Every other
             candidate file skips it. *)
          let shorthands =
            if is_defining || decl.dkind = KField then
              Driver_lsp_scope.record_shorthands target doc_text
            else []
          in
          let pattern_shorthands =
            if decl.dkind = KField then
              Driver_lsp_scope.pattern_shorthands target doc_text
            else []
          in
          let shorthand_field_matches span =
            (* [Point { x }] and [case Point { x }] when renaming the
               field: the token binds or uses a local, so the chain
               resolver will not attribute it to the field. The record
               type path does. *)
            decl.dkind = KField
            &&
            let from_pattern =
              List.find_opt (fun (s, _, _) -> s = span) pattern_shorthands
              |> Option.map (fun (_, path, _) -> path)
            in
            let from_literal =
              match
                Driver_lsp_field_at.field_name_at target doc_text (fst span)
              with
              | Some (Driver_lsp_field_at.Record_field (path, _)) -> Some path
              | _ -> None
            in
            match
              match from_pattern with
              | Some _ as path -> path
              | None -> from_literal
            with
            | None -> false
            | Some path -> (
                match
                  resolve_type_path ~roots ~documents ~uri:doc_uri target
                    doc_text path
                with
                | Some type_decl ->
                    members_of_type ~roots ~documents ~uri:doc_uri target
                      doc_text type_decl
                    |> List.exists (same_decl defining_path decl)
                | None -> false)
          in
          let using_spans =
            if is_defining then must_consume_using_spans target doc_text decl
            else []
          in
          let token_occurrence span =
            let start, _ = span in
            let make oreplacement =
              Some
                { ouri = doc_uri; otext = doc_text; ospan = span; oreplacement }
            in
            if is_defining && List.mem span using_spans then make Plain
            else if is_defining && span = decl_span then
              if List.mem span shorthands then make Binding_shorthand
              else make Plain
            else if List.mem span shorthands && shorthand_field_matches span
            then make Field_shorthand
            else
              match
                List.find_opt
                  (fun u -> u.Driver_lsp_scope.uspan = span)
                  scope_uses
              with
              | Some use_ ->
                  if use_.Driver_lsp_scope.ubinding = Some decl_span then
                    if List.mem span shorthands then make Binding_shorthand
                    else make Plain
                  else None
              | None -> (
                  match
                    Driver_lsp_at.resolve_at_detailed ~roots ~documents
                      ~uri:doc_uri target doc_text start
                  with
                  | Some resolved
                    when same_decl defining_path decl resolved.decl ->
                      make Plain
                  | _ -> None)
          in
          let from_tokens =
            Driver_lsp_scan.occurrences target doc_text decl.dname
            |> List.filter (fun span ->
                is_defining || plausible_shape doc_text span)
            |> List.filter_map token_occurrence
          in
          (* Format placeholders are not tokens. Scope analysis records
             them as uses of the binding they name. *)
          let from_placeholders =
            scope_uses
            |> List.filter (fun use_ ->
                use_.Driver_lsp_scope.ubinding = Some decl_span
                && not
                     (List.exists
                        (fun occurrence ->
                          occurrence.ospan = use_.Driver_lsp_scope.uspan)
                        from_tokens))
            |> List.map (fun use_ ->
                {
                  ouri = doc_uri;
                  otext = doc_text;
                  ospan = use_.Driver_lsp_scope.uspan;
                  oreplacement = Plain;
                })
          in
          from_tokens @ from_placeholders
      in
      candidates
      |> List.concat_map (fun (doc_uri, doc_text) ->
          in_file ~roots doc_uri doc_text)
      |> List.sort_uniq (fun a b ->
          match
            compare
              (normalize (path_of_uri a.ouri))
              (normalize (path_of_uri b.ouri))
          with
          | 0 -> compare a.ospan b.ospan
          | order -> order)

let renameable info =
  match info.decl with
  | None -> false
  | Some decl ->
      (not info.definition_only) && (not decl.dsynthetic)
      && decl.dspan <> Span.dummy
      && Driver_modules.stdlib_identity_of_path (path_of_uri decl.duri) = None
      (* A standard library file found through a workspace root is
         still standard library, even when the compiler's own search
         cannot see the tree to say so. *)
      &&
      let parts = String.split_on_char '/' (path_of_uri decl.duri) in
      let rec has_stdlib_package = function
        | "stdlib" :: pkg :: _ -> List.mem pkg Driver_modules.stdlib_names
        | _ :: rest -> has_stdlib_package rest
        | [] -> false
      in
      not (has_stdlib_package parts)

let locations_json ~include_declaration info occurrences =
  let occurrences =
    if include_declaration then occurrences
    else
      match info.decl with
      | Some decl ->
          List.filter
            (fun occurrence ->
              not
                (normalize (path_of_uri occurrence.ouri)
                 = normalize (path_of_uri decl.duri)
                && fst occurrence.ospan = decl.dspan.Span.start_off))
            occurrences
      | None -> occurrences
  in
  (* One line index per file: converting each occurrence from byte
     zero made a workspace-wide result quadratic in file size. *)
  let indexes = Hashtbl.create 16 in
  let index_of occurrence =
    match Hashtbl.find_opt indexes occurrence.ouri with
    | Some index -> index
    | None ->
        let index = Driver_lsp_pos.line_index_of_text occurrence.otext in
        Hashtbl.replace indexes occurrence.ouri index;
        index
  in
  JArr
    (List.map
       (fun occurrence ->
         let start, stop = occurrence.ospan in
         JObj
           [
             ("uri", JStr occurrence.ouri);
             ( "range",
               Driver_lsp_pos.range_json_indexed (index_of occurrence) start
                 stop );
           ])
       occurrences)

let workspace_edit_json info ~new_name occurrences =
  let by_uri =
    occurrences
    |> List.fold_left
         (fun acc occurrence ->
           let edits =
             Option.value (List.assoc_opt occurrence.ouri acc) ~default:[]
           in
           (occurrence.ouri, occurrence :: edits)
           :: List.remove_assoc occurrence.ouri acc)
         []
  in
  JObj
    [
      ( "changes",
        JObj
          (List.map
             (fun (doc_uri, edits) ->
               let index =
                 match edits with
                 | occurrence :: _ ->
                     Driver_lsp_pos.line_index_of_text occurrence.otext
                 | [] -> Driver_lsp_pos.line_index_of_text ""
               in
               ( doc_uri,
                 JArr
                   (List.map
                      (fun occurrence ->
                        let start, stop = occurrence.ospan in
                        JObj
                          [
                            ( "range",
                              Driver_lsp_pos.range_json_indexed index start stop
                            );
                            ( "newText",
                              JStr
                                (replacement_text occurrence.oreplacement
                                   ~old:info.word ~new_name) );
                          ])
                      (List.rev edits)) ))
             by_uri) );
    ]

let organize_imports uri text =
  (* Sort and dedupe each contiguous block of import binding lines.
     Only lines that are exactly an import binding take part, so the
     edit cannot disturb anything else. *)
  let lines = String.split_on_char '\n' text in
  let import_line line =
    let trimmed = String.trim line in
    let starts =
      String.starts_with ~prefix:"const " trimmed
      || String.starts_with ~prefix:"pub const " trimmed
    in
    starts
    &&
    let rec find i =
      i + 8 <= String.length trimmed
      && (String.sub trimmed i 8 = "@import(" || find (i + 1))
    in
    find 0
  in
  let rec blocks idx run acc = function
    | [] ->
        if run <> [] then (idx - List.length run, List.rev run) :: acc else acc
    | line :: rest ->
        if import_line line then blocks (idx + 1) (line :: run) acc rest
        else
          blocks (idx + 1) []
            (if run <> [] then (idx - List.length run, List.rev run) :: acc
             else acc)
            rest
  in
  blocks 0 [] [] lines
  |> List.filter_map (fun (first_line, block) ->
      if List.length block < 2 then None
      else
        let import_path line =
          match (String.index_opt line '"', String.rindex_opt line '"') with
          | Some first, Some last when last > first ->
              String.sub line (first + 1) (last - first - 1)
          | _ -> String.trim line
        in
        let sorted =
          block
          |> List.sort (fun a b ->
              match compare (import_path a) (import_path b) with
              | 0 -> compare (String.trim a) (String.trim b)
              | order -> order)
          |> List.fold_left
               (fun acc line ->
                 match acc with
                 | prev :: _ when String.trim prev = String.trim line -> acc
                 | _ -> line :: acc)
               []
          |> List.rev
        in
        if sorted = block then None
        else
          let start_off =
            lines
            |> List.filteri (fun i _ -> i < first_line)
            |> List.fold_left (fun acc l -> acc + String.length l + 1) 0
          in
          let end_off =
            start_off
            + List.fold_left (fun acc l -> acc + String.length l + 1) 0 block
            - 1
          in
          Some
            (JObj
               [
                 ("title", JStr "Organize imports");
                 ("kind", JStr "source.organizeImports");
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
                                         Driver_lsp_pos.range_json text
                                           start_off end_off );
                                       ( "newText",
                                         JStr (String.concat "\n" sorted) );
                                     ];
                                 ] );
                           ] );
                     ] );
               ]))
