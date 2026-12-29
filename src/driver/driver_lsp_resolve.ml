open Va_base
open Driver_lsp_decls

let text_of_uri ~documents uri =
  match List.assoc_opt uri documents with
  | Some text -> Some text
  | None -> (
      try Some (In_channel.with_open_bin (path_of_uri uri) In_channel.input_all)
      with Sys_error _ -> None)

let module_text ~documents ~uri literal =
  let from_file = path_of_uri uri in
  let path =
    match Driver_modules.resolve_import_path ~from_file literal with
    | Some path -> Some path
    | None -> Driver_modules.stdlib_package_path literal
  in
  match path with
  | None -> None
  | Some path ->
      let dep_uri = uri_of_path path in
      Option.map (fun text -> (dep_uri, text)) (text_of_uri ~documents dep_uri)

(* Members the compiler provides without a source declaration: the fmt
   print family and the builtin package values. Signatures match the
   surface the type checker accepts. *)
let synthetic_members ~uri literal =
  let fn name params detail =
    make ~uri ~kind:KFn ~name ~span:Span.dummy ~full:Span.dummy ~detail
      ~pub:true ~params ()
  in
  match literal with
  | "fmt" ->
      [
        fn "print"
          [ "template: str"; "...args" ]
          "fn print(template: str, ...args): void | io.IoError";
        fn "println"
          [ "template: str"; "...args" ]
          "fn println(template: str, ...args): void | io.IoError";
        fn "eprint"
          [ "template: str"; "...args" ]
          "fn eprint(template: str, ...args): void | io.IoError";
        fn "eprintln"
          [ "template: str"; "...args" ]
          "fn eprintln(template: str, ...args): void | io.IoError";
        fn "write"
          [ "writer: io.Writer"; "template: str"; "...args" ]
          "fn write(writer: io.Writer, template: str, ...args): void | \
           io.IoError";
        fn "writeln"
          [ "writer: io.Writer"; "template: str"; "...args" ]
          "fn writeln(writer: io.Writer, template: str, ...args): void | \
           io.IoError";
      ]
  | "builtin" ->
      List.map
        (fun (name, ty) ->
          make ~uri ~kind:KConst ~name ~span:Span.dummy ~full:Span.dummy
            ~detail:("const " ^ name ^ ": " ^ ty)
            ~pub:true ())
        [
          ("os", "builtin.Os");
          ("arch", "builtin.Arch");
          ("endian", "builtin.Endian");
          ("mode", "builtin.BuildMode");
          ("ptr_bits", "u8");
          ("compiler_version", "str");
        ]
  | _ -> []

let members_of_literal ~documents ~uri target literal =
  let from_source =
    match module_text ~documents ~uri literal with
    | Some (dep_uri, dep_text) ->
        declarations ~uri:dep_uri target dep_text
        |> List.filter (fun d -> d.dpub)
    | None -> []
  in
  let synthetic =
    synthetic_members ~uri:(uri_of_path (path_of_uri uri)) literal
    |> List.filter (fun s ->
        not (List.exists (fun d -> d.dname = s.dname) from_source))
  in
  from_source @ synthetic

let module_members ~documents ~uri target text alias =
  match
    List.find_opt
      (fun (name, _, _) -> name = alias)
      (import_bindings target text)
  with
  | Some (_, literal, _) -> members_of_literal ~documents ~uri target literal
  | None -> []

let all_declarations ?(documents = []) ~uri target text =
  let own = declarations ~uri target text in
  let imported =
    import_bindings target text
    |> List.concat_map (fun (_, literal, _) ->
        members_of_literal ~documents ~uri target literal)
  in
  own @ imported

(* Resolve a type path such as ["Point"] or ["io"; "Writer"] written in a
   document to the type declaration it names. *)
let resolve_type_path ~documents ~uri target text = function
  | [ name ] ->
      List.find_opt
        (fun d ->
          d.dname = name
          && match d.dkind with KStruct | KEnum | KType -> true | _ -> false)
        (declarations ~uri target text)
  | [ alias; name ] ->
      List.find_opt
        (fun d ->
          d.dname = name
          && match d.dkind with KStruct | KEnum | KType -> true | _ -> false)
        (module_members ~documents ~uri target text alias)
  | _ -> None

let type_decl_of ~documents ~uri target text decl =
  match decl.dty with
  | Some path -> resolve_type_path ~documents ~uri target text path
  | None -> None

(* Members reachable through a value or type: fields and variants of the
   type, plus methods whose self parameter names the type. Methods live in
   the module that declares the type. *)
let members_of_type ~documents ~uri target text (type_decl : decl) =
  let siblings =
    if type_decl.duri = uri then declarations ~uri target text
    else
      match text_of_uri ~documents type_decl.duri with
      | Some dep_text -> declarations ~uri:type_decl.duri target dep_text
      | None -> []
  in
  let methods =
    siblings
    |> List.filter (fun d ->
        d.dkind = KFn
        && d.dself = Some type_decl.dname
        && (type_decl.duri = uri || d.dpub))
  in
  type_decl.dchildren @ methods

let resolve_chain ~documents ~uri target text chain =
  let own = declarations ~uri target text in
  let find name decls = List.find_opt (fun d -> d.dname = name) decls in
  match chain with
  | [] -> None
  | [ name ] -> (
      match find name own with
      | Some _ as found -> found
      | None -> find name (locals ~uri target text))
  | head :: rest -> (
      (* Head is an import alias, a type, or a value with a known type. *)
      let start =
        match find head own with
        | Some d when d.dkind = KModule ->
            Option.map
              (fun literal ->
                (`Members (members_of_literal ~documents ~uri target literal), d))
              d.dimport
        | Some d
          when match d.dkind with KStruct | KEnum | KType -> true | _ -> false
          ->
            Some (`Members (members_of_type ~documents ~uri target text d), d)
        | Some d -> (
            match type_decl_of ~documents ~uri target text d with
            | Some type_decl ->
                Some
                  ( `Members
                      (members_of_type ~documents ~uri target text type_decl),
                    d )
            | None -> None)
        | None -> (
            match find head (locals ~uri target text) with
            | Some d -> (
                match type_decl_of ~documents ~uri target text d with
                | Some type_decl ->
                    Some
                      ( `Members
                          (members_of_type ~documents ~uri target text type_decl),
                        d )
                | None -> None)
            | None -> None)
      in
      match start with
      | None -> None
      | Some (`Members members, _) ->
          let rec step members = function
            | [] -> None
            | [ name ] -> find name members
            | name :: more -> (
                match find name members with
                | Some d
                  when match d.dkind with
                       | KStruct | KEnum | KType -> true
                       | _ -> false ->
                    step (members_of_type ~documents ~uri target text d) more
                | Some d -> (
                    (* Field of known type: continue into that type. The
                       annotation is written in the declaring module, so
                       resolve it there when we have its text. *)
                    let decl_text =
                      if d.duri = uri then Some text
                      else text_of_uri ~documents d.duri
                    in
                    match (decl_text, d.dty) with
                    | Some decl_text, Some path -> (
                        match
                          resolve_type_path ~documents ~uri:d.duri target
                            decl_text path
                        with
                        | Some type_decl ->
                            step
                              (members_of_type ~documents ~uri target text
                                 type_decl)
                              more
                        | None -> None)
                    | _ -> None)
                | None -> None)
          in
          step members rest)

let resolve_at ~documents ~uri target text offset =
  let chain, _ = Driver_lsp_pos.chain_before text offset in
  resolve_chain ~documents ~uri target text chain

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
