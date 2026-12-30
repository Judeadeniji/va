open Va_base

(* User module resolution and manifest checks: relative imports may
   not leave the package root, and pub(package) members may only be
   used inside their own package. *)

let decode_import_literal text =
  let n = String.length text in
  if n >= 2 && text.[0] = '"' && text.[n - 1] = '"' then
    Some (String.sub text 1 (n - 2))
  else None

(* Import bindings in a file: (binding name, import literal, literal
   span) triples, including imports selected by a top-level [if]. The
   span covers the quoted path string, quotes included: that string
   is the token an import diagnostic blames, never the binding name
   it is assigned to. *)
let rec import_bindings_of_items items =
  List.concat_map
    (fun (item : Va_syntax.Ast.item) ->
      match item.idesc with
      | Va_syntax.Ast.Item_binding
          {
            bpattern = { pat_desc = Va_syntax.Ast.Pat_name id; _ };
            binit =
              Some
                {
                  Va_syntax.Ast.edesc =
                    Va_syntax.Ast.Expr_intrinsic
                      ( { Va_syntax.Ast.name = "import"; _ },
                        [
                          ({
                             Va_syntax.Ast.edesc =
                               Va_syntax.Ast.Expr_literal lit;
                             _;
                           } as arg);
                        ] );
                  _;
                };
            _;
          } -> (
          match decode_import_literal lit.ltext with
          | Some literal -> [ (id.name, literal, arg.espan) ]
          | None -> [])
      | Va_syntax.Ast.Item_comptime
          (_, { Va_syntax.Ast.edesc = Va_syntax.Ast.Expr_if ife; _ }) -> (
          let of_block (b : Va_syntax.Ast.block) =
            import_bindings_of_items
              (List.filter_map
                 (fun (stmt : Va_syntax.Ast.stmt) ->
                   match stmt.sdesc with
                   | Va_syntax.Ast.Stmt_decl item -> Some item
                   | _ -> None)
                 b.bstmts)
          in
          of_block ife.if_then
          @
          match ife.if_else with
          | None -> []
          | Some (Va_syntax.Ast.Else_block b) -> of_block b
          | Some (Va_syntax.Ast.Else_if x) ->
              import_bindings_of_items
                [
                  {
                    Va_syntax.Ast.idesc =
                      Va_syntax.Ast.Item_comptime (Va_syntax.Ast.Private, x);
                    ispan = x.espan;
                    iattrs = [];
                    idocs = [];
                  };
                ])
      | _ -> [])
    items

let import_bindings_of_source source =
  let file, _ = Va_syntax.Parser.parse_file_recover Target.default source in
  import_bindings_of_items file.fitems

(* Imports this target actually selects: a top-level [if] branch the
   target facts prove dead does not load its imports. Checked dead
   branches (constant flags, optimize) still load theirs. *)
let imports_of_parsed target file =
  let pruned = Va_hir.Builtin_prune.prune_file target file in
  List.map
    (fun (_, literal, _) -> literal)
    (import_bindings_of_items pruned.fitems)

let imports_of_source target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  imports_of_parsed target file

(* Selected imports with the span of each quoted path string, for
   diagnostics that blame the import itself. *)
let imports_with_spans_of_parsed target file =
  let pruned = Va_hir.Builtin_prune.prune_file target file in
  List.map
    (fun (_, literal, span) -> (literal, span))
    (import_bindings_of_items pruned.fitems)

let imports_with_spans_of_source target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  imports_with_spans_of_parsed target file

(* Lexically normalize to an absolute path, resolving "." and ".."
   without touching the filesystem. *)
let normalize_path path =
  let absolute =
    if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path
    else path
  in
  let parts =
    List.fold_left
      (fun acc part ->
        match part with
        | "" | "." -> acc
        | ".." -> ( match acc with _ :: rest -> rest | [] -> [])
        | part -> part :: acc)
      []
      (String.split_on_char '/' absolute)
  in
  "/" ^ String.concat "/" (List.rev parts)

let canonical path =
  try Unix.realpath path with Unix.Unix_error _ -> normalize_path path

let within ~root path =
  let under root path =
    path = root || String.starts_with ~prefix:(root ^ "/") path
  in
  under (normalize_path root) (normalize_path path)
  || under (canonical root) (canonical path)

(* va.toml manifest: [dependencies] name = { path = "..." } or
   name = "..." path strings; [link] libs = ["m", ...]. *)
let find_manifest from_file = Driver_package_model.nearest_manifest from_file
let package_root_of_file file = Option.map Filename.dirname (find_manifest file)

(* Which package a file belongs to: its va.toml directory, or its own
   directory for manifest-less single-file programs. *)
let package_identity file =
  match package_root_of_file file with
  | Some root -> canonical root
  | None -> "loose:" ^ canonical (Filename.dirname file)

let stdlib_names =
  [
    "builtin";
    "mem";
    "heap";
    "collections";
    "string";
    "fmt";
    "io";
    "fs";
    "math";
    "os";
    "process";
    "time";
    "thread";
    "sync";
    "backdrop";
    "testing";
    "debug";
    "sys";
  ]

let manifest_deps ?target manifest_path =
  let root = Filename.dirname manifest_path in
  match Driver_package.parse_manifest ?target manifest_path with
  | Error _ -> []
  | Ok (manifest, _) ->
      List.filter_map
        (fun (dep : Driver_package.dep) ->
          match dep.dpath with
          | Some path -> Some (dep.dname, path)
          | None -> (
              if dep.dgit <> None || dep.durl <> None then
                Some (dep.dname, Filename.concat ".va-deps" dep.dname)
              else
                match Driver_package_ops.resolve_registry_dep root dep with
                | Some path -> Some (dep.dname, path)
                | None -> None))
        manifest.mdeps

(* Standard library packages are ordinary VA sources under
   [stdlib/<pkg>/lib.va] in the toolchain root, entry beside
   [va.toml] with implementation modules in [src/]. Their canonical
   module identity is the package name itself, so nominal types are
   [mem.Allocator], [io.Writer], and so on everywhere. Packages
   without a source tree yet (builtin, sync, testing, debug, sys)
   stay compiler-backed. *)
let stdlib_root () =
  let candidates =
    (match Sys.getenv_opt "VA_STDLIB_DIR" with
      | Some dir -> [ dir ]
      | None -> [])
    @ [
        Filename.concat (Filename.dirname Sys.executable_name) "../../../stdlib";
        Filename.concat (Filename.dirname Sys.executable_name) "../stdlib";
        "stdlib";
      ]
  in
  List.find_opt
    (fun dir ->
      Sys.file_exists (Filename.concat dir "mem/lib.va")
      || Sys.file_exists (Filename.concat dir "mem/src/lib.va")
      || Sys.file_exists (Filename.concat dir "mem/index.va"))
    candidates

let stdlib_package_path literal =
  if List.mem literal stdlib_names then
    match stdlib_root () with
    | Some root -> (
        let pkg_dir = Filename.concat root literal in
        match Driver_package_model.resolve_root pkg_dir with
        | Ok pkg -> pkg.pentry
        | Error _ ->
            let lib = Filename.concat pkg_dir "src/lib.va" in
            if Sys.file_exists lib then Some lib else None)
    | None -> None
  else None

let stdlib_identity_of_path path =
  match stdlib_root () with
  | None -> None
  | Some root ->
      let root = try Unix.realpath root with Unix.Unix_error _ -> root in
      let path = try Unix.realpath path with Unix.Unix_error _ -> path in
      let prefix = root ^ Filename.dir_sep in
      if String.starts_with ~prefix path then
        let rest =
          String.sub path (String.length prefix)
            (String.length path - String.length prefix)
        in
        match String.split_on_char '/' rest with
        | pkg :: _ when List.mem pkg stdlib_names -> Some pkg
        | _ -> None
      else None

(* Canonical module identity: only the package entry carries the
   bare package name. Implementation modules are distinct modules
   named [pkg/<relative path>]; giving every file in the package
   the package identity would collapse them into one cached module,
   but the package prefix keeps stdlib-only checks (synchronized
   types, backdrop internals) working inside the package. *)
let identity_of_stdlib_rest = function
  | ([ pkg; "lib.va" ] | [ pkg; "index.va" ] | [ pkg; "src"; "lib.va" ])
    when List.mem pkg stdlib_names ->
      Some pkg
  | pkg :: (_ :: _ as rel) when List.mem pkg stdlib_names ->
      Some (pkg ^ "/" ^ String.concat "/" rel)
  | _ -> None

let stdlib_entry_identity_of_path path =
  let path = try Unix.realpath path with Unix.Unix_error _ -> path in
  let under_root =
    match stdlib_root () with
    | None -> None
    | Some root ->
        let root = try Unix.realpath root with Unix.Unix_error _ -> root in
        let prefix = root ^ Filename.dir_sep in
        if String.starts_with ~prefix path then
          Some
            (String.sub path (String.length prefix)
               (String.length path - String.length prefix))
        else None
  in
  match under_root with
  | Some rest -> identity_of_stdlib_rest (String.split_on_char '/' rest)
  | None ->
      (* A copied binary finds no stdlib next to itself, but the
         server still locates packages through the workspace roots
         ([stdlib_package_path_from]). Those files need the same
         package identity, or one package loads under two names and
         its type functions stop resolving across the copies.
         Recognize the stdlib layout itself: a [stdlib/<pkg>]
         directory holding the package entry. *)
      let parts = String.split_on_char '/' path in
      let rec find prefix = function
        | "stdlib" :: (pkg :: _ as rest)
          when List.mem pkg stdlib_names
               && Sys.file_exists
                    (String.concat "/" (List.rev prefix)
                    ^ "/stdlib/" ^ pkg ^ "/lib.va") ->
            identity_of_stdlib_rest rest
        | part :: rest -> find (part :: prefix) rest
        | [] -> None
      in
      find [] parts

(* [alias] import shorthand: a shorter spelling for a package,
   module, or folder with a long import path. Expansion replaces the
   import literal's head with the target before any resolution, so
   the target keeps exactly the identity the long form would have:
   an alias to "mem" is the mem package, an alias to a local module
   is that module. Aliases may chain; cycles error. A relative or
   package-root-relative target is rewritten relative to the
   importing file, since the alias is written relative to the
   manifest. A folder target with its own va.toml means that
   package's entry; a plain folder means its index.va. A file target
   that is another package's entry (the standard library's own
   manifests spell a sibling package this way, for example
   [helper = "../collections/lib.va"] inside stdlib/fmt) means that
   package: when the entry is a standard library package the
   expansion is the package name itself, so the alias and the long
   form are one module, never a duplicate loose copy.

   The boolean result is the manifest's sanction: an alias declared
   in va.toml may point across a package boundary, exactly as a
   dependency path may, while a relative import written in source
   may not. Resolution of a sanctioned expansion therefore skips
   the boundary check that a written relative import must pass.
   Only the importing file's own package manifest is consulted, so
   one package's aliases never leak into another package's files,
   standard library files included. *)
let expand_alias ~from_file literal =
  match find_manifest from_file with
  | None -> Ok (literal, false)
  | Some manifest_path -> (
      match Driver_package.parse_manifest manifest_path with
      | Error _ -> Ok (literal, false)
      | Ok (manifest, _) ->
          let aliases = manifest.Driver_package.maliases in
          if aliases = [] then Ok (literal, false)
          else
            let root = Filename.dirname manifest_path in
            let absolute path =
              normalize_path
                (if Filename.is_relative path then
                   Filename.concat (Sys.getcwd ()) path
                 else path)
            in
            let relative_literal target_abs =
              let dir =
                String.split_on_char '/' (absolute (Filename.dirname from_file))
              in
              let target = String.split_on_char '/' target_abs in
              let rec common a b =
                match (a, b) with
                | x :: xs, y :: ys when x = y -> 1 + common xs ys
                | _ -> 0
              in
              let shared = common dir target in
              let ups = List.length dir - shared in
              let rest = List.filteri (fun i _ -> i >= shared) target in
              let parts = List.init ups (fun _ -> "..") @ rest in
              let joined = String.concat "/" parts in
              if ups = 0 then "./" ^ joined else joined
            in
            let exists path =
              Sys.file_exists path
              || Sys.file_exists (path ^ ".va")
              || Sys.file_exists (Filename.concat path "index.va")
              || Sys.file_exists (Filename.concat path "va.toml")
            in
            let local_target target =
              (* Some absolute file/folder when [target] names code
                 by relative or root-relative path. The target may
                 leave this package: the manifest declaring the
                 alias is the sanction for crossing, as with a
                 dependency path. *)
              let candidate =
                if
                  String.starts_with ~prefix:"./" target
                  || String.starts_with ~prefix:"../" target
                  || target = "." || target = ".."
                then
                  let path = absolute (Filename.concat root target) in
                  if exists path then Some path else None
                else
                  let head =
                    match String.split_on_char '/' target with
                    | h :: _ -> h
                    | [] -> target
                  in
                  if
                    List.mem head stdlib_names
                    || List.mem_assoc head aliases
                    || List.mem_assoc head (manifest_deps manifest_path)
                  then None
                  else
                    let under_root = absolute (Filename.concat root target) in
                    if exists under_root then Some under_root else None
              in
              Option.map
                (fun path ->
                  if Sys.file_exists (Filename.concat path "va.toml") then
                    match Driver_package_model.resolve_root path with
                    | Ok pkg -> (
                        match pkg.Driver_package_model.pentry with
                        | Some entry -> absolute entry
                        | None -> path)
                    | Error _ -> path
                  else path)
                candidate
            in
            let rec expand seen literal =
              let head, suffix =
                match String.split_on_char '/' literal with
                | h :: rest -> (h, rest)
                | [] -> (literal, [])
              in
              match List.assoc_opt head aliases with
              | None -> Ok (literal, false)
              | Some target -> (
                  if List.mem head seen then
                    Error
                      (Printf.sprintf
                         "error[E0202]: import alias `%s` in va.toml [alias] \
                          refers to itself through %s. Point the alias at a \
                          package, module, or folder"
                         head
                         (String.concat " -> " (List.rev (head :: seen))))
                  else
                    let joined =
                      match suffix with
                      | [] -> target
                      | _ -> target ^ "/" ^ String.concat "/" suffix
                    in
                    match local_target joined with
                    | Some path -> (
                        (* A standard library entry reached by path
                           is the package itself, under its package
                           name, not a second copy of the file. *)
                        match stdlib_entry_identity_of_path path with
                        | Some identity when not (String.contains identity '/')
                          ->
                            Ok (identity, false)
                        | _ -> Ok (relative_literal path, true))
                    | None ->
                        let joined_head =
                          match String.split_on_char '/' joined with
                          | h :: _ -> h
                          | [] -> joined
                        in
                        if
                          List.mem joined_head stdlib_names
                          || List.mem_assoc joined_head aliases
                          || List.mem_assoc joined_head
                               (manifest_deps manifest_path)
                        then expand (head :: seen) joined
                        else
                          Error
                            (Printf.sprintf
                               "error[E0202]: import alias `%s` in va.toml \
                                [alias] points at \"%s\", which does not exist \
                                relative to %s and is not a standard library \
                                package, a dependency, or another alias. Fix \
                                the target in va.toml, for example %s = \
                                \"src/helpers\", %s = \
                                \"../collections/lib.va\", or %s = \
                                \"collections\""
                               head joined root head head head))
            in
            expand [] literal)

let dep_base ?target ~from_file literal =
  match find_manifest from_file with
  | None -> None
  | Some manifest -> (
      let root = Filename.dirname manifest in
      let head =
        match String.split_on_char '/' literal with
        | h :: _ -> h
        | [] -> literal
      in
      match List.assoc_opt head (manifest_deps ?target manifest) with
      | None -> None
      | Some dep_path ->
          let rest =
            if literal = head then ""
            else
              String.sub literal
                (String.length head + 1)
                (String.length literal - String.length head - 1)
          in
          let base =
            if Filename.is_relative dep_path then Filename.concat root dep_path
            else dep_path
          in
          Some (head, base, rest))

(* Plain diagnostic when an import would leave the package it starts
   in, or escape a dependency through ".." segments. *)
let import_escape_error_inner ~from_file literal =
  if String.starts_with ~prefix:"/" literal then
    Some
      (Printf.sprintf
         "error[E0202]: import \"%s\" in %s is an absolute path. Imports must \
          be relative to the importing file or name a dependency from va.toml"
         literal from_file)
  else
    let segments = String.split_on_char '/' literal in
    if List.mem ".." segments then
      match dep_base ~from_file literal with
      | Some (head, base, rest)
        when not (within ~root:base (Filename.concat base rest)) ->
          Some
            (Printf.sprintf
               "error[E0202]: import \"%s\" in %s escapes dependency `%s`. \
                Import a file inside that package, or declare the code you \
                need as its own dependency in va.toml"
               literal from_file head)
      | _ -> (
          match package_root_of_file from_file with
          | Some root
            when not
                   (within ~root
                      (Filename.concat (Filename.dirname from_file) literal)) ->
              Some
                (Printf.sprintf
                   "error[E0202]: import \"%s\" in %s leaves the package \
                    rooted at %s. Relative imports cannot go above the package \
                    root; declare the other code as a dependency in va.toml \
                    and import it by name, or move the file inside the package"
                   literal from_file root)
          | _ -> None)
    else None

type import_resolution =
  | Resolved of string
  | Not_found
  | Ambiguous of string * string

let is_file p = Sys.file_exists p && not (Sys.is_directory p)

(* An extensionless import is ambiguous when both [x.va] and
   [x/index.va] exist: picking one silently would hide the other. *)
let boundary_error ~from_file literal =
  if String.starts_with ~prefix:"." literal then
    let target = Filename.concat (Filename.dirname from_file) literal in
    let target_file =
      List.find_opt is_file
        [ target; target ^ ".va"; Filename.concat target "index.va" ]
    in
    match target_file with
    | None -> None
    | Some target ->
        let importer_root = package_root_of_file from_file in
        let target_root = package_root_of_file target in
        let canon = Option.map canonical in
        if canon importer_root = canon target_root then None
        else
          Some
            (Printf.sprintf
               "error[E0202]: import \"%s\" in %s leaves the package: it \
                crosses a package boundary. Relative imports stay inside one \
                package; declare the other package as a dependency in va.toml \
                and import its entry by name, or give it a shorter name under \
                [alias] in va.toml and import that name"
               literal from_file)
  else None

(* [alias_sanctioned] marks a literal produced by expanding an
   [alias] declared in the importing file's own va.toml: the
   manifest may point across a package boundary, as a dependency
   path may, so the boundary and escape checks that a written
   relative import must pass do not apply. Absolute paths stay
   rejected either way. *)
let import_escape_error ?(alias_sanctioned = false) ~from_file literal =
  if String.starts_with ~prefix:"/" literal then
    import_escape_error_inner ~from_file literal
  else if alias_sanctioned then None
  else
    match boundary_error ~from_file literal with
    | Some _ as e -> e
    | None -> import_escape_error_inner ~from_file literal

let resolve_import ?(alias_sanctioned = false) ~from_file literal =
  if import_escape_error ~alias_sanctioned ~from_file literal <> None then
    Not_found
  else
    let dir = Filename.dirname from_file in
    let exact = Filename.concat dir literal in
    let with_ext = Filename.concat dir (literal ^ ".va") in
    let index = Filename.concat (Filename.concat dir literal) "index.va" in
    if is_file exact then Resolved (normalize_path exact)
    else if is_file with_ext && is_file index then
      Ambiguous (normalize_path with_ext, normalize_path index)
    else if is_file with_ext then Resolved (normalize_path with_ext)
    else if is_file index then Resolved (normalize_path index)
    else Not_found

let ambiguous_error literal first second =
  Printf.sprintf
    "error[E0202]: import \"%s\" is ambiguous: both %s and %s exist. Remove or \
     rename one of them, or import the file by its full path"
    literal first second

(* Resolution never prints: callers report [import_error] once, instead
   of an ambiguity note here plus a generic unknown-import error there. *)
let resolve_import_path ?(alias_sanctioned = false) ~from_file literal =
  match resolve_import ~alias_sanctioned ~from_file literal with
  | Resolved path -> Some path
  | Not_found | Ambiguous _ -> None

(* Import names the importing file's own manifest declares, for
   completion: dependency names and [alias] names, in declaration
   order. Another package's manifest is never consulted. *)
let manifest_import_names ~from_file =
  match find_manifest from_file with
  | None -> ([], [])
  | Some manifest_path -> (
      match Driver_package.parse_manifest manifest_path with
      | Error _ -> ([], [])
      | Ok (manifest, _) ->
          ( List.map fst (manifest_deps manifest_path),
            List.map fst manifest.Driver_package.maliases ))

(* Alias provenance for editor identification: when [literal]'s head
   is an [alias] declared in the importing file's own va.toml, the
   alias name, the target as written in the declaration, and the
   literal expansion resolves to (the package name for a standard
   library target, however it was spelled). [None] for a literal
   that is not an alias. Resolution semantics are untouched; this
   only remembers what expansion would otherwise forget. *)
let alias_info ~from_file literal =
  let head =
    match String.split_on_char '/' literal with h :: _ -> h | [] -> literal
  in
  match find_manifest from_file with
  | None -> None
  | Some manifest_path -> (
      match Driver_package.parse_manifest manifest_path with
      | Error _ -> None
      | Ok (manifest, _) -> (
          match List.assoc_opt head manifest.Driver_package.maliases with
          | None -> None
          | Some written ->
              let resolved =
                match expand_alias ~from_file literal with
                | Ok (expanded, _) -> expanded
                | Error _ -> written
              in
              Some (head, written, resolved)))

(* The directory a declared import name points into, for completing
   a subpath after [name/]: a dependency's package root, an alias
   target folder or package root, or a standard library package
   root. [None] when the name points at a plain module file, where
   a subpath has nothing to complete. *)
let import_name_target_dir ~from_file name =
  let dir_of_entry path =
    match Filename.basename path with
    | "index.va" | "lib.va" | "main.va" -> Some (Filename.dirname path)
    | _ -> None
  in
  match dep_base ~from_file name with
  | Some (_, base, _) -> Some base
  | None -> (
      match expand_alias ~from_file name with
      | Ok (expanded, alias_sanctioned) when expanded <> name -> (
          match resolve_import_path ~alias_sanctioned ~from_file expanded with
          | Some path -> dir_of_entry path
          | None ->
              if List.mem expanded stdlib_names then
                Option.map
                  (fun root -> Filename.concat root expanded)
                  (stdlib_root ())
              else None)
      | _ ->
          if List.mem name stdlib_names then
            Option.map (fun root -> Filename.concat root name) (stdlib_root ())
          else None)

let dep_root_candidates base =
  List.filter is_file
    [
      Filename.concat base "src/lib.va";
      Filename.concat base "src/main.va";
      Filename.concat base "index.va";
    ]

let manifest_ambiguous ?target ~from_file literal =
  match dep_base ?target ~from_file literal with
  | None -> None
  | Some (_, base, rest) ->
      let with_ext = Filename.concat base (rest ^ ".va") in
      let index = Filename.concat (Filename.concat base rest) "index.va" in
      if rest <> "" && is_file with_ext && is_file index then
        Some (normalize_path with_ext, normalize_path index)
      else if rest = "" then
        match dep_root_candidates base with
        | first :: second :: _ ->
            Some (normalize_path first, normalize_path second)
        | _ -> None
      else None

let import_error ?target ?(alias_sanctioned = false) ~from_file literal =
  (* A dependency entry named like a standard library package makes
     the import both a stdlib import and a declared alias.
     Dependencies are for third-party and local packages; standard
     library packages need no declaration. *)
  let head =
    match String.split_on_char '/' literal with h :: _ -> h | [] -> literal
  in
  if List.mem head stdlib_names && dep_base ?target ~from_file literal <> None
  then
    Some
      (Printf.sprintf
         "error[E0202]: dependency `%s` in va.toml names a standard library \
          package. Standard library packages need no declaration: remove this \
          entry and import it directly with @import(\"%s\"). Dependencies are \
          for third-party and local packages; to depend on a different \
          package, give it an alias that is not a standard library name"
         head head)
  else
    match import_escape_error ~alias_sanctioned ~from_file literal with
    | Some _ as msg -> msg
    | None -> (
        match resolve_import ~alias_sanctioned ~from_file literal with
        | Ambiguous (first, second) ->
            Some (ambiguous_error literal first second)
        | Resolved local
          when (not (String.starts_with ~prefix:"." literal))
               && (not (String.starts_with ~prefix:"/" literal))
               && (List.mem
                     (match String.split_on_char '/' literal with
                     | h :: _ -> h
                     | [] -> literal)
                     stdlib_names
                  || dep_base ?target ~from_file literal <> None) ->
            Some
              (Printf.sprintf
                 "error[E0202]: import \"%s\" is ambiguous: the local file %s \
                  shadows %s. Rename the local file, or import it by its \
                  relative path (\"./%s\")"
                 literal local
                 (if
                    List.mem
                      (match String.split_on_char '/' literal with
                      | h :: _ -> h
                      | [] -> literal)
                      stdlib_names
                  then "the standard library package of that name"
                  else "the dependency of that name in va.toml")
                 literal)
        | Resolved _ | Not_found -> (
            match manifest_ambiguous ?target ~from_file literal with
            | Some (first, second) ->
                Some (ambiguous_error literal first second)
            | None -> None))

let resolve_manifest_import ?target ~from_file literal =
  match dep_base ?target ~from_file literal with
  | None -> None
  | Some (_, base, rest) -> (
      match Driver_package_model.resolve_root ?target base with
      | Error _ ->
          Option.map normalize_path
            (List.find_opt is_file
               (List.map (Filename.concat base)
                  [ "src/lib.va"; "src/main.va"; "index.va" ]))
      | Ok pkg -> (
          if rest <> "" then
            (* Subpath: legacy resolution retained in 0.1.0, warning via
               import_warnings; entry-only from 0.2.0. *)
            let candidates =
              [
                Filename.concat base rest;
                Filename.concat base (rest ^ ".va");
                Filename.concat (Filename.concat base rest) "index.va";
              ]
            in
            Option.map normalize_path
              (List.find_opt
                 (fun p -> within ~root:base p && is_file p)
                 candidates)
          else
            match
              (pkg.pmanifest.mentry, Driver_package_model.legacy_entry pkg)
            with
            | Some _, Some legacy
              when Option.map canonical pkg.pentry <> Some (canonical legacy) ->
                Some (normalize_path legacy)
            | _ -> pkg.pentry))

let import_warnings ?target ~from_file literal =
  match dep_base ?target ~from_file literal with
  | None -> []
  | Some (head, base, rest) -> (
      match Driver_package_model.resolve_root ?target base with
      | Error _ -> []
      | Ok pkg ->
          let sub =
            if rest = "" then []
            else
              [
                Printf.sprintf
                  "warning[W0202]: import \"%s\" reaches inside \
                   dependency                    `%s`; packages are imported \
                   through their entry only.                    Import \"%s\" \
                   and use what its entry exports. This                    \
                   becomes an error in VA %s"
                  literal head head Driver_package_model.boundary_minor;
              ]
          in
          let legacy =
            match
              ( pkg.pmanifest.mentry,
                pkg.pentry,
                Driver_package_model.legacy_entry pkg )
            with
            | Some declared, Some entry, Some legacy
              when rest = "" && canonical entry <> canonical legacy ->
                [
                  Printf.sprintf
                    "warning[W0202]: dependency `%s` declares entry \
                     =                      \"%s\", which older VA ignored in \
                     favor of %s. The                      legacy file is \
                     still imported in VA %s; the \
                     declared                      entry takes effect in VA %s"
                    head declared legacy Driver_package_model.current_minor
                    Driver_package_model.boundary_minor;
                ]
            | _ -> []
          in
          sub @ legacy @ pkg.pdiagnostics)

let read_source path =
  try Some (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error _ -> None

(* Members of a file marked pub(package): visible inside its package,
   rejected from any other package. *)
let pub_package_members_of_items items =
  List.filter_map
    (fun (item : Va_syntax.Ast.item) ->
      let open Va_syntax.Ast in
      match item.idesc with
      | Item_fn { fname; fowner = None; fvis = Pub_package; _ } ->
          Some (fname.name, None)
      | Item_struct { sname; svis = Pub_package; _ } -> Some (sname.name, None)
      | Item_enum { ename; evis = Pub_package; _ } -> Some (ename.name, None)
      | Item_type_alias { tname; tvis = Pub_package; _ } ->
          Some (tname.name, None)
      | Item_binding
          { bpattern = { pat_desc = Pat_name id; _ }; bvis = Pub_package; _ } ->
          Some (id.name, None)
      | _ -> None)
    items

(* Dotted name chains starting at an import binding, from the token
   stream so strings and comments cannot produce false uses:
   dep.member and reexport.helper.member both appear. *)
let member_chains source binding_names =
  let tokens =
    (Va_syntax.Lexer.tokenize_recover Target.default source).tokens
    |> List.filter (fun (tok : Va_syntax.Token.t) ->
        match tok.kind with
        | Va_syntax.Token.Newline | Va_syntax.Token.Doc_comment _ -> false
        | _ -> true)
  in
  let is_dot (tok : Va_syntax.Token.t) =
    tok.kind = Va_syntax.Token.Punct Va_syntax.Token.Dot
  in
  let rec collect acc = function
    | dot :: member :: rest
      when is_dot dot && member.Va_syntax.Token.kind = Va_syntax.Token.Ident ->
        collect (member.lexeme :: acc) rest
    | rest -> (List.rev acc, rest)
  in
  let rec scan acc = function
    | [] -> List.rev acc
    | tok :: rest
      when tok.Va_syntax.Token.kind = Va_syntax.Token.Ident
           && List.mem tok.lexeme binding_names -> (
        match collect [] rest with
        | [], rest -> scan acc rest
        | members, rest -> scan ((tok.lexeme, members) :: acc) rest)
    | _ :: rest -> scan acc rest
  in
  scan [] tokens

(* Walk the import graph from the entry file checking import escapes
   and pub(package) use across package boundaries. Dependency
   manifests met along the way are validated too, so a broken or
   unpinned transitive dependency is not silently carried along. *)
let check_import_graph ?config ?target ~skip_manifest entry =
  let visited = ref [] in
  let checked_manifests =
    ref (match skip_manifest with Some m -> [ canonical m ] | None -> [])
  in
  (* Per-file facts are computed once per check. Without these
     caches every dotted chain re-parsed its target file (for
     pub(package) members and import bindings), re-tokenized the
     caller (for member chains), and re-walked directories (for
     package identity), which made manifest validation cost more
     than parsing and typechecking combined on stdlib imports. *)
  let canonical_cache = ref [] in
  let canonical file =
    match List.assoc_opt file !canonical_cache with
    | Some path -> path
    | None ->
        let path = canonical file in
        canonical_cache := (file, path) :: !canonical_cache;
        path
  in
  let source_cache = ref [] in
  let source_of file =
    match List.assoc_opt (canonical file) !source_cache with
    | Some source -> source
    | None ->
        let source = read_source file in
        source_cache := (canonical file, source) :: !source_cache;
        source
  in
  let facts_cache = ref [] in
  let facts_of file =
    match List.assoc_opt (canonical file) !facts_cache with
    | Some facts -> facts
    | None ->
        let facts =
          match source_of file with
          | None -> None
          | Some source ->
              let parsed, _ =
                Va_syntax.Parser.parse_file_recover Target.default source
              in
              Some
                ( parsed,
                  pub_package_members_of_items parsed.fitems,
                  import_bindings_of_items parsed.fitems )
        in
        facts_cache := (canonical file, facts) :: !facts_cache;
        facts
  in
  let package_cache = ref [] in
  let package_identity file =
    match List.assoc_opt (canonical file) !package_cache with
    | Some identity -> identity
    | None ->
        let identity = package_identity file in
        package_cache := (canonical file, identity) :: !package_cache;
        identity
  in
  let resolve ?(alias_sanctioned = false) ~from_file literal =
    match resolve_import_path ~alias_sanctioned ~from_file literal with
    | Some _ as path -> path
    | None -> (
        match resolve_manifest_import ?target ~from_file literal with
        | Some _ as path -> path
        | None -> stdlib_package_path literal)
  in
  let validate_dep_manifest file =
    match find_manifest file with
    | None -> Ok ()
    | Some manifest_path ->
        if List.mem (canonical manifest_path) !checked_manifests then Ok ()
        else (
          checked_manifests := canonical manifest_path :: !checked_manifests;
          match Driver_package.parse_manifest manifest_path with
          | Error msg -> Error msg
          | Ok (manifest, parse_errors) -> (
              match
                Driver_package_ops.validate
                  (Filename.dirname manifest_path)
                  manifest parse_errors
              with
              | [] -> Ok ()
              | errors -> Error (String.concat "\n" errors)))
  in
  (* Check one dotted chain against the file it starts in, following
     re-exported imports (re.helper.member) one hop at a time. *)
  let rec check_chain ~caller ~caller_package target_file = function
    | [] -> Ok ()
    | member :: rest -> (
        match facts_of target_file with
        | None -> Ok ()
        | Some (_, pub_members, target_bindings) -> (
            if
              package_identity target_file <> caller_package
              && List.mem_assoc member pub_members
            then
              let hint =
                match List.assoc_opt member pub_members with
                | Some (Some method_name) ->
                    Printf.sprintf
                      " It is a method: call it on its receiver as `%s()`."
                      method_name
                | _ -> ""
              in
              Error
                (Printf.sprintf
                   "error[E0202]: `%s` is marked pub(package) in %s, so it can \
                    only be used inside its own package, not from %s.%s Mark \
                    it `pub` there if other packages should use it as a free \
                    function, or move the caller into that package"
                   member target_file caller hint)
            else
              match rest with
              | [] -> Ok ()
              | _ -> (
                  match
                    List.find_opt (fun (n, _, _) -> n = member) target_bindings
                  with
                  | Some (_, literal, _) -> (
                      let literal, alias_sanctioned =
                        match expand_alias ~from_file:target_file literal with
                        | Ok expanded -> expanded
                        | Error _ -> (literal, false)
                      in
                      match
                        resolve ~alias_sanctioned ~from_file:target_file literal
                      with
                      | Some next ->
                          check_chain ~caller ~caller_package next rest
                      | None -> Ok ())
                  | None -> Ok ())))
  in
  let rec visit file =
    if List.mem (canonical file) !visited then Ok ()
    else (
      visited := canonical file :: !visited;
      match (source_of file, facts_of file) with
      | None, _ | _, None -> Ok ()
      | Some source, Some (parsed, _, bindings) ->
          (* Simple aliases: const alias = dep (or dep.helper). *)
          let aliases =
            List.filter_map
              (fun (item : Va_syntax.Ast.item) ->
                match item.idesc with
                | Va_syntax.Ast.Item_binding
                    {
                      bpattern = { pat_desc = Va_syntax.Ast.Pat_name id; _ };
                      binit =
                        Some
                          {
                            Va_syntax.Ast.edesc = Va_syntax.Ast.Expr_name path;
                            _;
                          };
                      _;
                    } -> (
                    match
                      List.map
                        (fun (part : Va_syntax.Ast.ident) -> part.name)
                        path
                    with
                    | head :: members
                      when List.exists (fun (n, _, _) -> n = head) bindings ->
                        Some (id.name, head, members)
                    | _ -> None)
                | _ -> None)
              parsed.fitems
          in
          let caller_package = package_identity file in
          let all_chains =
            member_chains source
              (List.map (fun (n, _, _) -> n) bindings
              @ List.map (fun (alias, _, _) -> alias) aliases)
          in
          let check_binding (name, literal, span) =
            let literal, alias_sanctioned =
              match expand_alias ~from_file:file literal with
              | Ok expanded -> expanded
              | Error _ -> (literal, false)
            in
            List.iter (Printf.eprintf "%s\n")
              (import_warnings ?target ~from_file:file literal);
            match
              import_escape_error ~alias_sanctioned ~from_file:file literal
            with
            | Some msg ->
                Error
                  (Driver_diag.format_import_error ?config ~file ~source
                     ~segments:[] ~span msg)
            | None -> (
                match resolve ~alias_sanctioned ~from_file:file literal with
                | None -> Ok ()
                | Some target -> (
                    match validate_dep_manifest target with
                    | Error _ as e -> e
                    | Ok () ->
                        let names =
                          name
                          :: List.filter_map
                               (fun (alias, head, _) ->
                                 if head = name then Some alias else None)
                               aliases
                        in
                        let chains =
                          List.filter
                            (fun (binding, _) -> List.mem binding names)
                            all_chains
                        in
                        let rec go = function
                          | [] -> visit target
                          | (binding, members) :: rest -> (
                              let prefix =
                                match
                                  List.find_opt
                                    (fun (alias, _, _) -> alias = binding)
                                    aliases
                                with
                                | Some (_, _, prefix) -> prefix
                                | None -> []
                              in
                              match
                                check_chain ~caller:file ~caller_package target
                                  (prefix @ members)
                              with
                              | Error _ as e -> e
                              | Ok () -> go rest)
                        in
                        go chains))
          in
          let rec go = function
            | [] -> Ok ()
            | binding :: rest -> (
                match check_binding binding with
                | Error _ as e -> e
                | Ok () -> go rest)
          in
          go bindings)
  in
  visit entry

(* Verified on build/check: the lockfile must still describe exactly
   the pinned revisions and content hashes that are on disk. *)
let verify_lockfile manifest_path =
  let root = Filename.dirname manifest_path in
  let lock = Filename.concat root "va.lock" in
  match Driver_package.parse_manifest manifest_path with
  | Error msg -> Error msg
  | Ok (manifest, _) -> (
      if not (Sys.file_exists lock) then
        if
          List.exists
            (fun (dep : Driver_package.dep) ->
              dep.dgit <> None || dep.durl <> None)
            manifest.Driver_package.mall_deps
        then
          Error
            "error[E0202]: this package has git or tarball dependencies but no \
             va.lock, so the exact code being built is not pinned. Run `va \
             update` in the package directory to fetch them and create va.lock"
        else Ok ()
      else
        match read_source lock with
        | None -> Error ("error[E0202]: cannot read " ^ lock)
        | Some locked ->
            if locked = Driver_package_ops.lockfile_text root manifest then
              Ok ()
            else
              Error
                "error[E0202]: va.lock is stale: it does not match the \
                 dependencies on disk: a pinned revision, archive hash, or \
                 file content has changed since it was written. Run `va \
                 update` to refresh va.lock, or restore the locked code")

(* [link] libs for a package and, recursively, every package it
   depends on: a library shipping a system-library requirement must
   not silently fail to link in its consumers. Each package root is
   visited once, so diamond dependencies contribute their libs once. *)
let collect_link_libs ?target manifest_path =
  let visited = ref [] in
  let rec go manifest_path =
    let root = Filename.dirname manifest_path in
    let key = normalize_path root in
    if List.mem key !visited then []
    else (
      visited := key :: !visited;
      match Driver_package.parse_manifest ?target manifest_path with
      | Error _ -> []
      | Ok (manifest, _) ->
          manifest.Driver_package.mnative_libs
          @ List.concat_map
              (fun (_name, dep_path) ->
                let dep_root =
                  if Filename.is_relative dep_path then
                    Filename.concat root dep_path
                  else dep_path
                in
                let dep_manifest = Filename.concat dep_root "va.toml" in
                if is_file dep_manifest then go dep_manifest else [])
              (manifest_deps ?target manifest_path))
  in
  go manifest_path

(* Manifest validation + [link] libs for the package containing
   [file] and its dependencies, plus the import-graph checks above
   and va.lock verification. *)
let manifest_check ?config ?target file =
  match find_manifest file with
  | None ->
      Result.map
        (fun () -> [])
        (check_import_graph ?config ?target ~skip_manifest:None file)
  | Some manifest_path -> (
      match Driver_package.parse_manifest ?target manifest_path with
      | Error msg -> Error msg
      | Ok (manifest, parse_errors) ->
          List.iter (Printf.eprintf "%s\n") manifest.mwarnings;
          let alias_errors =
            List.filter_map
              (fun (dep : Driver_package.dep) ->
                if List.mem dep.dname stdlib_names then
                  Some
                    (Printf.sprintf
                       "error[E0202]: dependency `%s` in va.toml names a \
                        standard library package. Standard library packages \
                        need no declaration: remove this entry and import it \
                        directly with @import(\"%s\"). Dependencies are for \
                        third-party and local packages; to depend on a \
                        different package, give it an alias that is not a \
                        standard library name"
                       dep.dname dep.dname)
                else if Some dep.dname = manifest.mname then
                  Some
                    (Printf.sprintf
                       "error[E0202]: dependency alias `%s` in va.toml is this \
                        package's own name. Rename the alias"
                       dep.dname)
                else None)
              manifest.mdeps
            @ List.filter_map
                (fun (name, _) ->
                  if
                    List.exists
                      (fun (dep : Driver_package.dep) -> dep.dname = name)
                      manifest.mdeps
                  then
                    Some
                      (Printf.sprintf
                         "error[E0202]: alias `%s` in va.toml [alias] has the \
                          same name as a dependency, so @import(\"%s\") would \
                          mean two things. Rename one of them"
                         name name)
                  else None)
                manifest.maliases
          in
          let validated =
            match alias_errors with
            | _ :: _ -> Error (String.concat "\n" alias_errors)
            | [] ->
                begin match
                  Driver_package_ops.validate
                    (Filename.dirname manifest_path)
                    manifest parse_errors
                with
                | [] -> Ok ()
                | errors -> Error (String.concat "\n" errors)
                end
          in
          Result.map
            (fun () -> collect_link_libs ?target manifest_path)
            (Result.bind
               (Result.bind validated (fun () ->
                    check_import_graph ?config ?target
                      ~skip_manifest:(Some manifest_path) file))
               (fun () -> verify_lockfile manifest_path)))

(* Entry-point resolution for `va build`/`run`/`check`/`test`/`bench`
   with no file argument: an `entry = "..."` key in va.toml's [package]
   section wins, then the conventional src/main.va (src/lib.va for
   check/test/bench on libraries). *)
let find_package_root () =
  Option.map Filename.dirname
    (Driver_package_model.nearest_manifest
       (Filename.concat (Sys.getcwd ()) "_.va"))

let package_name () =
  match find_package_root () with
  | None -> None
  | Some root -> (
      match Driver_package_model.resolve_root root with
      | Ok pkg -> pkg.pmanifest.mname
      | Error _ -> None)

let resolve_entry ~allow_lib =
  match find_package_root () with
  | None ->
      let root = Sys.getcwd () in
      List.find_opt is_file
        ([ Filename.concat root "src/main.va" ]
        @ if allow_lib then [ Filename.concat root "src/lib.va" ] else [])
  | Some root -> (
      match Driver_package_model.resolve_root root with
      | Error _ -> None
      | Ok pkg ->
          if allow_lib then
            match pkg.pentry with Some _ as e -> e | None -> pkg.pbin
          else pkg.pbin)

let stdlib_package_path_from ~roots ~from_file literal =
  match stdlib_package_path literal with
  | Some _ as p -> p
  | None ->
      let ancestors =
        let rec go dir acc =
          let parent = Filename.dirname dir in
          if parent = dir then acc else go parent (dir :: acc)
        in
        go (Filename.dirname from_file) []
      in
      List.find_map
        (fun root ->
          let pkg = Filename.concat (Filename.concat root "stdlib") literal in
          match Driver_package_model.resolve_root pkg with
          | Ok pkg -> pkg.pentry
          | Error _ -> None)
        (roots @ ancestors)

let import_candidates ~from_file literal =
  let dir = Filename.dirname from_file in
  [
    Filename.concat dir (literal ^ ".va");
    Filename.concat (Filename.concat dir literal) "index.va";
    Filename.concat dir literal;
  ]
  @ List.filter_map Fun.id
      [
        resolve_manifest_import ~from_file literal; stdlib_package_path literal;
      ]
