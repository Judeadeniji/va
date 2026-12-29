open Va_base
open Driver_lsp_decls

(* Cross-file resolution for the language server.

   Resolution is deliberately syntactic: declarations and locals come
   from the recovered AST, types come from annotations and from
   initializer shapes that name a type (record literals, calls with a
   known return type, copies). That covers the shapes people write
   most without running the type checker on every keystroke, and it
   keeps working in files that do not compile yet. Where the shape
   does not name a type, resolution returns [None] rather than
   guessing a same-named declaration from somewhere else. *)

let text_of_uri ~documents uri =
  match List.assoc_opt uri documents with
  | Some text -> Some text
  | None -> (
      try Some (In_channel.with_open_bin (path_of_uri uri) In_channel.input_all)
      with Sys_error _ -> None)

(* Standard library lookup beyond the compiler's own search. The
   compiler finds stdlib/<pkg>/index.va relative to the executable or
   the working directory. A server started by an editor has neither
   guarantee: the binary may be copied on its own, and the working
   directory is wherever the editor was launched. The workspace roots
   from initialize, the document's own ancestors, and the
   executable's ancestors are all places a toolchain tree can
   honestly be, marked by stdlib/mem/index.va the same way the
   compiler marks it. *)
let ancestors dir =
  let rec go dir acc =
    let parent = Filename.dirname dir in
    if parent = dir || List.length acc >= 12 then List.rev (dir :: acc)
    else go parent (dir :: acc)
  in
  go dir []

let stdlib_package_in root literal =
  let direct = Filename.concat (Filename.concat root literal) "index.va" in
  let nested =
    Filename.concat
      (Filename.concat (Filename.concat root "stdlib") literal)
      "index.va"
  in
  if
    Sys.file_exists (Filename.concat root "stdlib/mem/index.va")
    && Sys.file_exists nested
  then Some nested
  else if
    Filename.basename root = "stdlib"
    && Sys.file_exists (Filename.concat root "mem/index.va")
    && Sys.file_exists direct
  then Some direct
  else None

let find_stdlib_package ~roots ~from_file literal =
  if not (List.mem literal Driver_modules.stdlib_names) then None
  else
    match Driver_modules.stdlib_package_path literal with
    | Some _ as found -> found
    | None ->
        let starts =
          roots
          @ ancestors (Filename.dirname from_file)
          @ ancestors (Filename.dirname Sys.executable_name)
        in
        List.find_map (fun root -> stdlib_package_in root literal) starts

let module_path ~roots ~uri literal =
  let from_file = path_of_uri uri in
  match Driver_modules.resolve_import_path ~from_file literal with
  | Some path -> Some path
  | None -> find_stdlib_package ~roots ~from_file literal

let module_text ?(roots = []) ~documents ~uri literal =
  match module_path ~roots ~uri literal with
  | None -> None
  | Some path ->
      let dep_uri = uri_of_path path in
      Option.map (fun text -> (dep_uri, text)) (text_of_uri ~documents dep_uri)

(* Members the compiler provides without a source declaration: the fmt
   print family and the builtin package values. Signatures match the
   surface the type checker accepts. When the package source file is
   locatable, the declaration points at the top of that file, where
   the package explains itself, so ctrl-click on fmt.println lands
   somewhere true instead of nowhere. Without a locatable file the
   span stays dummy and definition returns null. *)
let synthetic_members ~uri ~locatable literal =
  let span = if locatable then Span.make 0 0 else Span.dummy in
  let fn name params detail =
    make ~uri ~kind:KFn ~name ~span ~full:span ~detail ~pub:true ~params
      ~synthetic:true ()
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
          make ~uri ~kind:KConst ~name ~span ~full:span
            ~detail:("const " ^ name ^ ": " ^ ty)
            ~pub:true ~synthetic:true ())
        [
          ("os", "builtin.Os");
          ("arch", "builtin.Arch");
          ("endian", "builtin.Endian");
          ("mode", "builtin.BuildMode");
          ("ptr_bits", "u8");
          ("compiler_version", "str");
        ]
  | _ -> []

let members_of_literal ?(roots = []) ~documents ~uri target literal =
  let located = module_text ~roots ~documents ~uri literal in
  let from_source =
    match located with
    | Some (dep_uri, dep_text) ->
        declarations ~uri:dep_uri target dep_text
        |> List.filter (fun d -> d.dpub)
    | None -> []
  in
  let synthetic_uri, locatable =
    match located with
    | Some (dep_uri, _) -> (dep_uri, true)
    | None -> (uri, false)
  in
  let synthetic =
    synthetic_members ~uri:synthetic_uri ~locatable literal
    |> List.filter (fun s ->
        not (List.exists (fun d -> d.dname = s.dname) from_source))
  in
  from_source @ synthetic

let module_members ?(roots = []) ~documents ~uri target text alias =
  match
    List.find_opt
      (fun (name, _, _) -> name = alias)
      (import_bindings target text)
  with
  | Some (_, literal, _) ->
      members_of_literal ~roots ~documents ~uri target literal
  | None -> []

let all_declarations ?(documents = []) ?(roots = []) ~uri target text =
  let own = declarations ~uri target text in
  let imported =
    import_bindings target text
    |> List.concat_map (fun (_, literal, _) ->
        members_of_literal ~roots ~documents ~uri target literal)
  in
  own @ imported

let is_type_kind = function
  | KStruct | KEnum | KType | KFn -> true
  | KConst | KVar | KField | KVariant | KModule | KParam | KTest -> false

(* Resolve a type path such as ["Point"], ["io"; "Writer"], or a type
   function such as ["collections"; "List"] written in a document. *)
let resolve_type_path ?(roots = []) ~documents ~uri target text = function
  | [ name ] ->
      List.find_opt
        (fun d -> d.dname = name && is_type_kind d.dkind)
        (declarations ~uri target text)
  | [ alias; name ] ->
      List.find_opt
        (fun d -> d.dname = name && is_type_kind d.dkind)
        (module_members ~roots ~documents ~uri target text alias)
  | _ -> None

(* The document a declaration's own annotations were written in. A
   return type or field type names types in its declaring module, not
   in the file that happens to use the value. *)
let decl_document ~documents ~uri text decl =
  if decl.duri = uri then (uri, text)
  else
    match text_of_uri ~documents decl.duri with
    | Some decl_text -> (decl.duri, decl_text)
    | None -> (uri, text)

let rec type_decl_of_fuel ~roots ~documents ~uri target text ~element fuel decl
    =
  if fuel <= 0 then None
  else
    let decl_uri, decl_text = decl_document ~documents ~uri text decl in
    match decl.dty with
    | Some path ->
        resolve_type_path ~roots ~documents ~uri:decl_uri target decl_text path
    | None -> (
        match decl.dinit with
        | None -> None
        | Some hint ->
            hint_type ~roots ~documents ~uri:decl_uri target decl_text ~element
              fuel decl hint)

and hint_type ~roots ~documents ~uri target text ~element fuel decl = function
  | Init_record path ->
      resolve_type_path ~roots ~documents ~uri target text path
  | Init_list inner ->
      if element then
        hint_type ~roots ~documents ~uri target text ~element fuel decl inner
      else None
  | Init_call chain -> (
      match
        resolve_chain_fuel ~roots ~documents ~uri target text
          ~at:(Some decl.dspan.Span.start_off) fuel chain
      with
      | Some callee ->
          call_result_type ~roots ~documents ~uri target text fuel callee
      | None -> None)
  | Init_name chain -> (
      match
        resolve_chain_fuel ~roots ~documents ~uri target text
          ~at:(Some decl.dspan.Span.start_off) fuel chain
      with
      | Some named -> (
          match named.dkind with
          | KVariant -> variant_parent ~roots ~documents ~uri target text named
          | _ ->
              type_decl_of_fuel ~roots ~documents ~uri target text
                ~element:false (fuel - 1) named)
      | None -> None)

and variant_parent ~roots ~documents ~uri target text variant =
  match variant.dparent with
  | None -> None
  | Some parent ->
      let variant_uri, variant_text =
        decl_document ~documents ~uri text variant
      in
      resolve_type_path ~roots ~documents ~uri:variant_uri target variant_text
        [ parent ]

and call_result_type ~roots ~documents ~uri target text fuel callee =
  match callee.dkind with
  | KStruct | KEnum | KType -> Some callee
  | KVariant -> variant_parent ~roots ~documents ~uri target text callee
  | KFn | KConst | KVar | KParam | KField ->
      type_decl_of_fuel ~roots ~documents ~uri target text ~element:false
        (fuel - 1) callee
  | KModule | KTest -> None

and members_of_type_fuel ~roots ~documents ~uri target text fuel type_decl =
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
  let own = type_decl.dchildren @ methods in
  (* A type alias has no fields or methods of its own; the aliased
     type's members are the value's members. *)
  match (type_decl.dkind, type_decl.dty) with
  | KType, Some path when fuel > 0 -> (
      let decl_uri, decl_text = decl_document ~documents ~uri text type_decl in
      match
        resolve_type_path ~roots ~documents ~uri:decl_uri target decl_text path
      with
      | Some target_decl ->
          own
          @ members_of_type_fuel ~roots ~documents ~uri target text (fuel - 1)
              target_decl
      | None -> own)
  | _ -> own

and resolve_chain_fuel ~roots ~documents ~uri target text ~at fuel chain =
  let own = declarations ~uri target text in
  let find name decls = List.find_opt (fun d -> d.dname = name) decls in
  (* The local binding in scope at [at]: declared before the use,
     inside the item that contains the use, nearest declaration wins.
     A use inside the binding's own initializer still sees the outer
     name. Without an offset, the first local of the name is the
     honest answer completion can give. *)
  let local_named name =
    let candidates =
      locals ~uri target text |> List.filter (fun d -> d.dname = name)
    in
    match at with
    | None -> ( match candidates with [] -> None | first :: _ -> Some first)
    | Some offset ->
        let in_scope decl =
          decl.dfull.Span.start_off <= offset
          && offset < decl.dfull.end_off
          && decl.dspan.end_off <= offset
          &&
          match decl.dinitializer with
          | Some init -> offset < init.Span.start_off || offset >= init.end_off
          | None -> true
        in
        candidates |> List.filter in_scope
        |> List.fold_left
             (fun best decl ->
               match best with
               | Some current
                 when current.dspan.Span.start_off >= decl.dspan.Span.start_off
                 ->
                   best
               | _ -> Some decl)
             None
  in
  let head_named name =
    match local_named name with
    | Some _ as local -> local
    | None -> find name own
  in
  match chain with
  | [] -> None
  | [ name ] -> head_named name
  | head :: rest -> (
      let start =
        match head_named head with
        | Some d when d.dkind = KModule ->
            Option.map
              (fun literal ->
                ( `Members
                    (members_of_literal ~roots ~documents ~uri target literal),
                  d ))
              d.dimport
        | Some d when is_type_kind d.dkind ->
            Some
              ( `Members
                  (members_of_type_fuel ~roots ~documents ~uri target text fuel
                     d),
                d )
        | Some d -> (
            match
              type_decl_of_fuel ~roots ~documents ~uri target text
                ~element:false fuel d
            with
            | Some type_decl ->
                Some
                  ( `Members
                      (members_of_type_fuel ~roots ~documents ~uri target text
                         fuel type_decl),
                    d )
            | None -> None)
        | None -> None
      in
      match start with
      | None -> None
      | Some (`Members members, _) ->
          let rec step members = function
            | [] -> None
            | [ name ] -> find name members
            | name :: more -> (
                match find name members with
                | Some d when d.dkind = KModule -> (
                    (* A re-exported module: [mid.inner.answer]. The
                       import literal is relative to the file that
                       binds it, not to the file using the chain. *)
                    match d.dimport with
                    | Some literal ->
                        step
                          (members_of_literal ~roots ~documents ~uri:d.duri
                             target literal)
                          more
                    | None -> None)
                | Some d when is_type_kind d.dkind ->
                    step
                      (members_of_type_fuel ~roots ~documents ~uri target text
                         fuel d)
                      more
                | Some d -> (
                    match
                      type_decl_of_fuel ~roots ~documents ~uri target text
                        ~element:false fuel d
                    with
                    | Some type_decl ->
                        step
                          (members_of_type_fuel ~roots ~documents ~uri target
                             text fuel type_decl)
                          more
                    | None -> None)
                | None -> None)
          in
          step members rest)

let type_decl_of ?(roots = []) ~documents ~uri target text decl =
  type_decl_of_fuel ~roots ~documents ~uri target text ~element:false 8 decl

let members_of_type ?(roots = []) ~documents ~uri target text type_decl =
  members_of_type_fuel ~roots ~documents ~uri target text 8 type_decl

let resolve_chain ?(roots = []) ?at ~documents ~uri target text chain =
  resolve_chain_fuel ~roots ~documents ~uri target text ~at 8 chain

let call_result_type ?(roots = []) ~documents ~uri target text callee =
  call_result_type ~roots ~documents ~uri target text 8 callee

let element_type_decl_of ?(roots = []) ~documents ~uri target text decl =
  type_decl_of_fuel ~roots ~documents ~uri target text ~element:true 8 decl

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
