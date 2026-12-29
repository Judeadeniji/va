open Va_base
module A = Va_syntax.Ast
open Driver_lsp_decls
open Driver_lsp_action_edit

(* Missing switch arms, generated from the diagnostic the compiler
   produced. Generated arms carry an [unreachable] placeholder body:
   it typechecks as any arm type and says plainly that the arm is
   not written yet, so applying the fix never silently invents a
   result. Payload bindings are generated with underscore names. *)

let split_missing text =
  (* Split on commas outside quotes, so string literal unions keep
     their commas. *)
  let parts = ref [] in
  let start = ref 0 in
  let in_string = ref false in
  for i = 0 to String.length text - 1 do
    match text.[i] with
    | '"' -> in_string := not !in_string
    | ',' when not !in_string ->
        parts := String.sub text !start (i - !start) :: !parts;
        start := i + 1
    | _ -> ()
  done;
  List.rev (String.sub text !start (String.length text - !start) :: !parts)
  |> List.map String.trim
  |> List.filter (fun part -> part <> "")

let missing_names message =
  let needle = ": missing " in
  let rec find i =
    if i + String.length needle > String.length message then None
    else if String.sub message i (String.length needle) = needle then
      Some (i + String.length needle)
    else find (i + 1)
  in
  match find 0 with
  | None -> []
  | Some start ->
      let rest = String.sub message start (String.length message - start) in
      let rest =
        match String.index_opt rest '.' with
        | Some dot when not (String.contains (String.sub rest 0 dot) '"') ->
            String.sub rest 0 dot
        | _ -> rest
      in
      split_missing rest

(* The members of an error-union or optional scrutinee, from its
   written or inferred type. The file has a non-exhaustive switch
   error, so HIR types may be unavailable; a binding initialized by
   a call falls back to that call's written return type. *)
let scrutinee_members ctx (scrutinee : A.expr) =
  let members_of_rendered rendered =
    if starts_with "?" rendered then
      [ String.sub rendered 1 (String.length rendered - 1) ]
    else String.split_on_char '|' rendered |> List.map String.trim
  in
  let type_of_detail detail =
    match String.index_opt detail ':' with
    | Some colon ->
        Some
          (String.trim
             (String.sub detail (colon + 1) (String.length detail - colon - 1)))
    | None -> None
  in
  let return_of_detail detail =
    match String.rindex_opt detail ')' with
    | Some close
      when close + 2 < String.length detail
           && String.sub detail (close + 1) 2 = ": " ->
        Some (String.sub detail (close + 3) (String.length detail - close - 3))
    | _ -> None
  in
  let resolve chain =
    Driver_lsp_resolve.resolve_chain ~roots:ctx.roots ~documents:ctx.documents
      ~uri:ctx.uri ctx.target ctx.text chain
  in
  let from_decl (decl : decl) =
    let decl =
      match
        Driver_lsp_types.enrich_decls ~cache:ctx.cache ~roots:ctx.roots
          ~documents:ctx.documents ~target:ctx.target [ decl ]
      with
      | enriched :: _ -> enriched
      | [] -> decl
    in
    match type_of_detail decl.ddetail with
    | Some rendered
      when starts_with "?" rendered || String.contains rendered '|' ->
        Some (members_of_rendered rendered)
    | _ -> (
        match decl.dinit with
        | Some (Init_call chain) -> (
            match resolve chain with
            | Some callee -> (
                match return_of_detail callee.ddetail with
                | Some rendered -> Some (members_of_rendered rendered)
                | None -> None)
            | None -> None)
        | _ -> None)
  in
  match scrutinee.edesc with
  | A.Expr_call (callee, _) -> (
      match Option.bind (chain_of_expr callee) resolve with
      | Some decl -> (
          match return_of_detail decl.ddetail with
          | Some rendered -> members_of_rendered rendered
          | None -> [])
      | None -> [])
  | _ -> (
      match Option.bind (chain_of_expr scrutinee) resolve with
      | Some decl -> Option.value (from_decl decl) ~default:[]
      | None -> [])

let switch_fix ctx (d : Diagnostic.t) =
  match expr_at_span ctx d with
  | Some ({ A.edesc = A.Expr_switch (scrutinee, arms); _ } as switch) -> (
      let covered_variants =
        arms
        |> List.filter (fun (arm : A.arm) -> arm.arm_guard = None)
        |> List.filter_map (fun (arm : A.arm) ->
            match arm.arm_pat with
            | Some { A.pat_desc = A.Pat_path path; _ } ->
                Some (List.hd (List.rev path)).A.name
            | Some { A.pat_desc = A.Pat_literal lit; _ } -> Some lit.ltext
            | _ -> None)
      in
      let covered_types =
        arms
        |> List.filter (fun (arm : A.arm) -> arm.arm_guard = None)
        |> List.filter_map (fun (arm : A.arm) ->
            match arm.arm_pat with
            | Some { A.pat_desc = A.Pat_type ty; _ } ->
                Some (Driver_lsp_render.render_ty ty)
            | _ -> None)
      in
      let arm_text pattern payload =
        "case " ^ pattern
        ^ (match payload with
          | [] -> ""
          | names -> " => |" ^ String.concat ", " names ^ "|")
        ^ " { unreachable }"
      in
      let enum_arms missing =
        let enums =
          Driver_lsp_infer.scrutinee_enums ~roots:ctx.roots
            ~documents:ctx.documents ~uri:ctx.uri ctx.target ctx.text scrutinee
        in
        match
          List.find_opt
            (fun (decl : decl) ->
              List.for_all
                (fun name ->
                  List.exists (fun child -> child.dname = name) decl.dchildren)
                missing)
            enums
        with
        | None -> None
        | Some enum_decl ->
            let prefix =
              let from_arms =
                arms
                |> List.find_map (fun (arm : A.arm) ->
                    match arm.arm_pat with
                    | Some { A.pat_desc = A.Pat_path path; _ }
                      when List.length path >= 2 ->
                        Some
                          (path |> List.rev |> List.tl |> List.rev
                          |> List.map (fun (id : A.ident) -> id.name)
                          |> String.concat ".")
                    | _ -> None)
              in
              match from_arms with
              | Some prefix -> prefix
              | None -> (
                  if enum_decl.duri = ctx.uri then enum_decl.dname
                  else
                    let alias =
                      import_bindings ctx.target ctx.text
                      |> List.find_map (fun (alias, literal, _) ->
                          Driver_lsp_resolve.members_of_literal ~roots:ctx.roots
                            ~documents:ctx.documents ~uri:ctx.uri ctx.target
                            literal
                          |> List.find_opt (fun decl ->
                              decl.dname = enum_decl.dname
                              && decl.duri = enum_decl.duri)
                          |> Option.map (fun _ -> alias))
                    in
                    match alias with
                    | Some alias -> alias ^ "." ^ enum_decl.dname
                    | None -> enum_decl.dname)
            in
            Some
              (List.map
                 (fun name ->
                   let payload =
                     match
                       List.find_opt
                         (fun child -> child.dname = name)
                         enum_decl.dchildren
                     with
                     | Some variant ->
                         List.map
                           (fun field -> "_" ^ field.dname)
                           variant.dchildren
                     | None -> []
                   in
                   arm_text (prefix ^ "." ^ name) payload)
                 missing)
      in
      let generated =
        if starts_with "duplicate switch arm" d.message then None
        else if starts_with "non-exhaustive switch over bool" d.message then
          Some
            ([ "true"; "false" ]
            |> List.filter (fun name -> not (List.mem name covered_variants))
            |> List.map (fun name -> arm_text name []))
        else if starts_with "non-exhaustive switch over literal union" d.message
        then
          Some (List.map (fun lit -> arm_text lit []) (missing_names d.message))
        else if
          starts_with "non-exhaustive switch over an error union" d.message
          || starts_with "non-exhaustive switch over an optional" d.message
        then
          (* Specific arms when the scrutinee's written type names
             the members; an else arm otherwise. An optional's null
             case has no pattern spelling the parser accepts today,
             so the else arm covers it. *)
          let members = scrutinee_members ctx scrutinee in
          let missing =
            List.filter
              (fun member -> not (List.mem member covered_types))
              members
          in
          let specific =
            List.map (fun member -> arm_text member [ "_value" ]) missing
          in
          if starts_with "non-exhaustive switch over an optional" d.message then
            Some (specific @ [ "else { unreachable }" ])
          else if specific <> [] then Some specific
          else Some [ "else { unreachable }" ]
        else if starts_with "non-exhaustive switch over" d.message then
          let missing = missing_names d.message in
          (* A general union names its missing arms as `case T`. *)
          let case_missing =
            missing
            |> List.filter_map (fun part ->
                let part = String.trim part in
                if
                  starts_with "`case " part && String.ends_with ~suffix:"`" part
                then
                  Some
                    (String.sub part 6 (String.length part - 7) |> String.trim)
                else None)
          in
          if case_missing <> [] then
            Some
              (List.map
                 (fun member -> arm_text member [ "_value" ])
                 case_missing)
          else
            match enum_arms missing with
            | Some arms -> Some arms
            | None -> Some [ "else { unreachable }" ]
        else if starts_with "this switch needs an `else` arm" d.message then
          Some [ "else { unreachable }" ]
        else None
      in
      match generated with
      | None | Some [] -> []
      | Some new_arms ->
          let close = switch.espan.Span.end_off - 1 in
          if close < 0 || ctx.text.[close] <> '}' then []
          else
            let switch_indent =
              indent_of ctx.text switch.espan.Span.start_off
            in
            let arm_indent =
              match arms with
              | arm :: _ -> indent_of ctx.text arm.arm_span.Span.start_off
              | [] -> switch_indent ^ "    "
            in
            let close_line = line_start ctx.text close in
            let before_close = String.trim (slice ctx.text close_line close) in
            let title =
              if new_arms = [ "else { unreachable }" ] then
                "Add else arm with `unreachable` placeholder"
              else "Add missing switch arms with `unreachable` placeholder"
            in
            if before_close = "" then
              let insertion =
                String.concat ""
                  (List.map (fun arm -> arm_indent ^ arm ^ "\n") new_arms)
              in
              [ action ctx title d [ insert close_line insertion ] ]
            else
              let insertion =
                "\n"
                ^ String.concat ""
                    (List.map (fun arm -> arm_indent ^ arm ^ "\n") new_arms)
                ^ switch_indent
              in
              [ action ctx title d [ insert close insertion ] ])
  | _ ->
      if starts_with "duplicate switch arm" d.message then
        (* The diagnostic spans the duplicate arm itself. *)
        match
          delete_lines_span ctx.text ~with_leading:false d.span.Span.start_off
            d.span.Span.end_off
        with
        | Some (start, stop) ->
            [
              action ctx "Remove duplicate switch arm" d
                [ replace start stop "" ];
            ]
        | None -> []
      else []
