open Driver_lsp_json
open Driver_lsp_decls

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

let item ?insert ?(snippet = false) ?filter ?sort ?edits ?text_edit ?data ~label
    ~kind ~detail () =
  JObj
    ([
       ("label", JStr label);
       ("kind", JNum (float_of_int kind));
       ("detail", JStr detail);
     ]
    @ (match filter with
      | Some text -> [ ("filterText", JStr text) ]
      | None -> [])
    @ (match sort with Some text -> [ ("sortText", JStr text) ] | None -> [])
    @ (match insert with
      | Some text ->
          [ ("insertText", JStr text) ]
          @ if snippet then [ ("insertTextFormat", JNum 2.0) ] else []
      | None -> [])
    @ (match text_edit with Some edit -> [ ("textEdit", edit) ] | None -> [])
    @ (match edits with
      | Some (_ :: _ as edits) -> [ ("additionalTextEdits", JArr edits) ]
      | _ -> [])
    @ match data with Some data -> [ ("data", data) ] | None -> [])

let decl_data ?detail (decl : decl) =
  if decl.dsynthetic then
    (* Compiler-provided members (the fmt print family, builtin values)
       have no declaration to re-read, so the reference carries the
       signature and doc itself. There are only a handful of them. *)
    JObj
      [
        ("va", JStr "synthetic");
        ("name", JStr decl.dname);
        ("detail", JStr (Option.value detail ~default:decl.ddetail));
        ("note", JStr decl.dnote);
        ("doc", JStr decl.ddoc);
      ]
  else
    JObj
      ([
         ("va", JStr "decl");
         ("uri", JStr decl.duri);
         ("name", JStr decl.dname);
         ("start", JNum (float_of_int decl.dspan.Va_base.Span.start_off));
         ("end", JNum (float_of_int decl.dspan.end_off));
       ]
      @
      match detail with
      | Some detail -> [ ("detail", JStr detail) ]
      | None -> [])

(* [Circle(radius: $1)] or [Rect(w: $1, h: $2)]: the field names are
   written for the user, since VA payload constructors name their
   fields, and each value is a tab stop. *)
let variant_snippet (decl : decl) =
  match decl.dchildren with
  | [] -> None
  | fields ->
      let args =
        List.mapi
          (fun i field -> field.dname ^ ": $" ^ string_of_int (i + 1))
          fields
      in
      Some (decl.dname ^ "(" ^ String.concat ", " args ^ ")")

let decl_item ?(method_ = false) ?label ?insert ?snippet ?detail ?filter ?sort
    ?edits ?text_edit (decl : decl) =
  let insert, snippet =
    match (insert, snippet) with
    | Some text, Some flag -> (Some text, flag)
    | Some text, None -> (Some text, false)
    | None, _ -> (
        match if decl.dkind = KVariant then variant_snippet decl else None with
        | Some text -> (Some text, true)
        | None -> (None, false))
  in
  item
    ~label:(Option.value label ~default:decl.dname)
    ~kind:(if method_ then 2 else completion_kind decl.dkind)
    ~detail:(Option.value detail ~default:decl.ddetail)
    ?insert ~snippet ?filter ?sort ?edits ?text_edit
    ~data:(decl_data ?detail decl) ()

let builtin_item ~label ~kind ~detail ~doc =
  item ~label ~kind ~detail
    ~data:
      (JObj
         [
           ("va", JStr "builtin");
           ("name", JStr label);
           ("detail", JStr detail);
           ("doc", JStr doc);
         ])
    ()

let builtin_fn_item (builtin : Driver_lsp_builtins.t) =
  item ~label:builtin.name
    ~kind:(if builtin.params = [] then 14 else 3)
    ~detail:builtin.signature ~insert:builtin.snippet ~snippet:true
    ~data:
      (JObj
         [
           ("va", JStr "builtin");
           ("name", JStr builtin.name);
           ("detail", JStr builtin.signature);
           ("doc", JStr builtin.doc);
         ])
    ()

let intrinsic_item (intrinsic : Driver_lsp_intrinsics.t) =
  item ~label:intrinsic.name ~kind:3 ~detail:intrinsic.signature
    ~insert:intrinsic.snippet ~snippet:true
    ~data:(JObj [ ("va", JStr "intrinsic"); ("name", JStr intrinsic.name) ])
    ()
