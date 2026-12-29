open Va_base
open Driver_lsp_json
open Driver_lsp_decls
open Driver_lsp_resolve

let location_json uri text start stop =
  JObj
    [ ("uri", JStr uri); ("range", Driver_lsp_pos.range_json text start stop) ]

let decl_location ~documents (decl : decl) =
  if decl.dspan = Span.dummy then None
  else
    match text_of_uri ~documents decl.duri with
    | Some decl_text ->
        Some
          (location_json decl.duri decl_text decl.dspan.Span.start_off
             decl.dspan.end_off)
    | None -> None

(* Definition of an import alias, at its binding or at a use, is
   the imported file. Jumping to the binding line itself reads as
   ctrl-click doing nothing. *)
let definition_location ~roots ~documents ~uri (decl : decl) =
  match (decl.dkind, decl.dimport) with
  | KModule, Some literal -> (
      match module_text ~roots ~documents ~uri literal with
      | Some (dep_uri, dep_text) -> Some (location_json dep_uri dep_text 0 0)
      | None -> decl_location ~documents decl)
  | _ -> decl_location ~documents decl

let hover ~cache ~roots ~documents ~target ~uri text offset =
  match Driver_lsp_intrinsics.at text offset with
  | Some (intrinsic, start, stop) ->
      Driver_lsp_intrinsics.hover_json text intrinsic start stop
  | None -> (
      match
        Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset
      with
      | Some info -> (
          match info.Driver_lsp_refs.decl with
          | Some decl ->
              let decl =
                match
                  Driver_lsp_types.enrich_decls ~cache ~roots ~documents ~target
                    [ decl ]
                with
                | enriched :: _ -> enriched
                | [] -> decl
              in
              let value =
                "```va\n"
                ^ (if decl.dhover <> "" then decl.dhover else decl.ddetail)
                ^ "\n```"
                ^ if decl.ddoc = "" then "" else "\n\n" ^ decl.ddoc
              in
              let start, stop = info.Driver_lsp_refs.word_span in
              JObj
                [
                  ( "contents",
                    JObj [ ("kind", JStr "markdown"); ("value", JStr value) ] );
                  ("range", Driver_lsp_pos.range_json text start stop);
                ]
          | None -> JNull)
      | None -> JNull)

let definition ~roots ~documents ~target ~uri text offset =
  (* Intrinsics have no source declaration. Null is deliberate:
     hover carries the signature, and a fake location would send
     the user somewhere meaningless. *)
  if Driver_lsp_intrinsics.at text offset <> None then JNull
  else
    match
      Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset
    with
    | Some { decl = Some decl; _ } -> (
        match definition_location ~roots ~documents ~uri decl with
        | Some location -> location
        | None -> JNull)
    | _ -> JNull

let type_definition ~roots ~documents ~target ~uri text offset =
  match Driver_lsp_refs.target_at ~roots ~documents ~target uri text offset with
  | Some { decl = Some decl; _ } -> (
      match type_decl_of ~roots ~documents ~uri target text decl with
      | Some type_decl -> (
          match decl_location ~documents type_decl with
          | Some location -> location
          | None -> JNull)
      | None -> JNull)
  | _ -> JNull
