open Va_base

let path_of_uri uri =
  if String.starts_with ~prefix:"file://" uri then
    String.sub uri 7 (String.length uri - 7)
  else uri

let uri_of_path path = "file://" ^ path

let rec render_ty (t : Va_syntax.Ast.ty) =
  let module A = Va_syntax.Ast in
  match t.tdesc with
  | A.Ty_name ids -> String.concat "." (List.map (fun i -> i.A.name) ids)
  | A.Ty_error -> "error"
  | A.Ty_optional inner -> "?" ^ render_ty inner
  | A.Ty_pointer inner -> "*" ^ render_ty inner
  | A.Ty_many_pointer inner -> "[*]" ^ render_ty inner
  | A.Ty_sentinel_pointer (_, inner) -> "[*:0]" ^ render_ty inner
  | A.Ty_slice inner -> "[]" ^ render_ty inner
  | A.Ty_array (_, inner) -> "[_] " ^ render_ty inner
  | A.Ty_tuple elems ->
      "(" ^ String.concat ", " (List.map render_ty elems) ^ ")"
  | A.Ty_union members -> String.concat " | " (List.map render_ty members)
  | A.Ty_literal lit -> lit.ltext
  | A.Ty_null -> "null"
  | A.Ty_applied (ids, args) ->
      String.concat "." (List.map (fun i -> i.A.name) ids)
      ^ "("
      ^ String.concat ", " (List.map render_ty args)
      ^ ")"
  | A.Ty_record _ | A.Ty_fn _ | A.Ty_invalid -> "..."

let render_param (p : Va_syntax.Ast.param) =
  let module A = Va_syntax.Ast in
  let name =
    match p.pdesc with
    | A.Param_name id -> id.name
    | A.Param_pattern _ -> "_"
    | A.Param_variadic -> "..."
  in
  match p.pty with Some t -> name ^ ": " ^ render_ty t | None -> name

type decl = { dname : string; dspan : Span.t; ddetail : string; duri : string }

let declarations ?(uri = "") target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  List.concat_map
    (fun (item : Va_syntax.Ast.item) ->
      let docs =
        String.concat "\n"
          (List.map (fun (d : Va_syntax.Ast.doc) -> d.dtext) item.idocs)
      in
      let with_docs detail =
        if docs = "" then detail else detail ^ "\n\n" ^ docs
      in
      match item.idesc with
      | Va_syntax.Ast.Item_fn f ->
          [
            {
              dname = f.fname.name;
              dspan = f.fname.nspan;
              ddetail =
                with_docs
                  (Printf.sprintf "fn %s(%s)%s" f.fname.name
                     (String.concat ", " (List.map render_param f.fsig.params))
                     (match f.fsig.ret with
                     | Some t -> ": " ^ render_ty t
                     | None -> ""));
              duri = uri;
            };
          ]
      | Va_syntax.Ast.Item_struct s ->
          [
            {
              dname = s.sname.name;
              dspan = s.sname.nspan;
              ddetail = with_docs ("struct " ^ s.sname.name);
              duri = uri;
            };
          ]
      | Va_syntax.Ast.Item_enum e ->
          [
            {
              dname = e.ename.name;
              dspan = e.ename.nspan;
              ddetail = with_docs ("enum " ^ e.ename.name);
              duri = uri;
            };
          ]
      | Va_syntax.Ast.Item_type_alias a ->
          [
            {
              dname = a.tname.name;
              dspan = a.tname.nspan;
              ddetail = with_docs ("type " ^ a.tname.name);
              duri = uri;
            };
          ]
      | Va_syntax.Ast.Item_binding b -> (
          let kind =
            match b.bkind with
            | Va_syntax.Ast.Bind_const -> "const"
            | Va_syntax.Ast.Bind_comptime_const -> "comptime const"
            | Va_syntax.Ast.Bind_var -> "var"
          in
          let rec names (pat : Va_syntax.Ast.pattern) =
            match pat.pat_desc with
            | Va_syntax.Ast.Pat_name id -> [ id ]
            | Va_syntax.Ast.Pat_tuple pats -> List.concat_map names pats
            | Va_syntax.Ast.Pat_record (_, fields) ->
                List.concat_map
                  (fun (field, sub) ->
                    match sub with None -> [ field ] | Some p -> names p)
                  fields
            | Va_syntax.Ast.Pat_wildcard | Va_syntax.Ast.Pat_literal _
            | Va_syntax.Ast.Pat_range _ | Va_syntax.Ast.Pat_path _
            | Va_syntax.Ast.Pat_type _ | Va_syntax.Ast.Pat_invalid ->
                []
          in
          (* One declaration per bound name, destructuring included.
             The detail spells the declaration form: [const name: T],
             [var name: T], [comptime const name: T]; without an
             annotation the type is inferred, so just [const name]. *)
          match names b.bpattern with
          | [] -> []
          | ids ->
              List.map
                (fun (id : Va_syntax.Ast.ident) ->
                  {
                    dname = id.name;
                    dspan = id.nspan;
                    ddetail =
                      with_docs
                        (match (b.bpattern.pat_desc, b.bty) with
                        | Va_syntax.Ast.Pat_name _, Some t ->
                            kind ^ " " ^ id.name ^ ": " ^ render_ty t
                        | _ -> kind ^ " " ^ id.name);
                    duri = uri;
                  })
                ids)
      | Va_syntax.Ast.Item_test _ | Va_syntax.Ast.Item_comptime _
      | Va_syntax.Ast.Item_invalid ->
          [])
    file.fitems

(* Cross-file diagnostics: resolve @import literals relative to the
   document, preferring open buffers over disk, and lower with the
   imported modules so member errors are real. Unknown imports get a
   diagnostic on the import itself. *)
let diagnostics_of ?(documents = []) ?(uri = "") target text =
  let file = path_of_uri uri in
  let read_dep path =
    match List.assoc_opt (uri_of_path path) documents with
    | Some t -> Some t
    | None -> (
        try Some (In_channel.with_open_bin path In_channel.input_all)
        with Sys_error _ -> None)
  in
  let rec load visited from_file source =
    let literals = Driver_modules.imports_of_source target source in
    List.fold_left
      (fun (imports, diags) literal ->
        match Driver_modules.resolve_import_path ~from_file literal with
        | Some path when not (List.mem path visited) -> (
            match read_dep path with
            | Some dep_source -> (
                let dep_imports, _ = load (path :: visited) path dep_source in
                match
                  Va_hir.lower_module_with_imports ~target ~imports:dep_imports
                    dep_source
                with
                | Ok hir ->
                    let canonical =
                      try Unix.realpath path with Unix.Unix_error _ -> path
                    in
                    ( ( literal,
                        canonical,
                        Driver_modules.package_identity from_file
                        = Driver_modules.package_identity path,
                        hir )
                      :: imports,
                      diags )
                | Error _ -> (imports, diags))
            | None -> (imports, diags))
        | Some _ -> (imports, diags)
        | None ->
            if List.mem literal Driver_modules.stdlib_names then (imports, diags)
            else
              let needle = "\"" ^ literal ^ "\"" in
              let start =
                let rec find i =
                  if i + String.length needle > String.length source then 0
                  else if String.sub source i (String.length needle) = needle
                  then i
                  else find (i + 1)
                in
                find 0
              in
              ( imports,
                Diagnostic.error ~code:"E0202"
                  ~span:(Span.make start (start + String.length needle))
                  ("unknown import \"" ^ literal
                 ^ "\": no such file or package. Check the path, or run `va \
                    update` if it is a dependency")
                :: diags ))
      ([], []) literals
  in
  let imports, import_diags = load [ file ] file text in
  match Va_hir.lower_module_with_imports ~target ~imports text with
  | Ok hir -> import_diags @ hir.Va_hir.Hir.mwarnings
  | Error diags -> import_diags @ diags

(* Declarations from this file plus its imported files, for hover,
   definition, and completion across files. *)
let all_declarations ?(documents = []) ~uri target text =
  let file = path_of_uri uri in
  let own = declarations ~uri target text in
  let imported =
    Driver_modules.imports_of_source target text
    |> List.concat_map (fun literal ->
        match Driver_modules.resolve_import_path ~from_file:file literal with
        | Some path -> (
            let dep_uri = uri_of_path path in
            let dep_text =
              match List.assoc_opt dep_uri documents with
              | Some t -> Some t
              | None -> (
                  try Some (In_channel.with_open_bin path In_channel.input_all)
                  with Sys_error _ -> None)
            in
            match dep_text with
            | Some t -> declarations ~uri:dep_uri target t
            | None -> [])
        | None -> [])
  in
  own @ imported
