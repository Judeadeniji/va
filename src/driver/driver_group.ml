open Va_base

(* M4 file suffix filtering: an import names a module, and the module
   is every selected file for that stem: the generic [<stem>.va] plus
   target variants ([<stem>_linux.va], [<stem>_unix.va],
   [<stem>_x86_64.va], [<stem>_linux_x86_64.va], ...). A directory
   import is every selected [.va] file in that directory. Excluded
   files are not read or parsed for this target; a declared-target
   matrix check parses each file on the targets that select it. *)
type module_group = {
  primary : string;
  files : string list;
  group_warnings : string list;
}

let dir_va_files dir =
  match Sys.readdir dir with
  | exception Sys_error _ -> []
  | entries ->
      Array.to_list entries
      |> List.filter (fun e -> Filename.check_suffix e ".va")
      |> List.sort String.compare
      |> List.map (Filename.concat dir)

let misspelled_warning path suggestion =
  Printf.sprintf
    "warning[L0002]: %s looks like a misspelled target suffix, so it is not \
     selected for any target. Rename it to %s if that is the target you meant, \
     or rename it so the last part is not close to a target name if it is a \
     generic file"
    path suggestion

let no_files_error ~target ~literal ~excluded =
  Printf.sprintf
    "error[E0202]: import \"%s\" has no files for target %s. The files that \
     exist are for other targets: %s. Add a generic file or a variant for this \
     target, or remove %s from the declared targets"
    literal
    (Target.target_name target)
    (String.concat ", " excluded)
    (Target.target_name target)

let group_of_candidates ?explicit ~target ~literal ~primary_hint candidates =
  let is_explicit path =
    match explicit with Some e -> e = path | None -> false
  in
  let selected = ref [] and excluded = ref [] and warnings = ref [] in
  List.iter
    (fun path ->
      (* An explicitly named file (the entry point) is never
         suffix-filtered: [15_freestanding.va] is a program the user
         pointed at, not the freestanding variant of module [15]. *)
      if is_explicit path then selected := path :: !selected
      else
        match Discovery.classify target path with
        | Discovery.Generic -> selected := path :: !selected
        | Discovery.Targeted { selected = true; _ } ->
            selected := path :: !selected
        | Discovery.Targeted { selected = false; _ } ->
            excluded := path :: !excluded
        | Discovery.Near_miss { suggestion; _ } ->
            warnings :=
              misspelled_warning path
                (Filename.concat (Filename.dirname path) suggestion)
              :: !warnings;
            excluded := path :: !excluded
        | Discovery.Not_va -> ())
    candidates;
  let selected = List.rev !selected in
  (* Explicit or generic file first, then variants in name order. *)
  let rank path =
    if is_explicit path then 0
    else
      match Discovery.classify target path with
      | Discovery.Generic -> 0
      | Discovery.Targeted _ | Discovery.Near_miss _ | Discovery.Not_va -> 1
  in
  let selected =
    List.sort
      (fun a b ->
        match compare (rank a) (rank b) with 0 -> String.compare a b | n -> n)
      selected
  in
  match selected with
  | [] ->
      if candidates = [] then Ok None
      else
        Error (no_files_error ~target ~literal ~excluded:(List.rev !excluded))
  | first :: _ ->
      let primary =
        match primary_hint with
        | Some hint when List.mem hint selected -> hint
        | _ -> first
      in
      Ok
        (Some
           {
             primary = Driver_modules.normalize_path primary;
             files = List.map Driver_modules.normalize_path selected;
             group_warnings = List.rev !warnings;
           })

let group_for_stem ~target ~literal ~dir ~stem =
  let candidates =
    List.filter
      (fun path ->
        let base = Filename.basename path in
        base = stem ^ ".va"
        ||
        match Discovery.classify target path with
        | Discovery.Targeted { stem = s; _ }
        | Discovery.Near_miss { stem = s; _ } ->
            s = stem
        | Discovery.Generic | Discovery.Not_va -> false)
      (dir_va_files dir)
  in
  group_of_candidates ~target ~literal
    ~primary_hint:(Some (Filename.concat dir (stem ^ ".va")))
    candidates

(* Stem variants of [path] in its own directory, for every target:
   selection happens in [group_of_candidates]. *)
let stem_variant_files ~target path =
  let dir = Filename.dirname path in
  let stem = Filename.chop_suffix (Filename.basename path) ".va" in
  List.filter
    (fun candidate ->
      let base = Filename.basename candidate in
      base = stem ^ ".va"
      ||
      match Discovery.classify target candidate with
      | Discovery.Targeted { stem = s; _ } | Discovery.Near_miss { stem = s; _ }
        ->
          s = stem
      | Discovery.Generic | Discovery.Not_va -> false)
    (dir_va_files dir)

(* A directory that is a package (it has a [va.toml]) groups around the
   entry the package model resolves: the declared [entry]/[bin], else
   the convention entry beside [va.toml]. There is no [src/lib.va]
   probe here; if that file is the entry, the model says so. When the
   entry sits beside [va.toml] or inside [src/], the flat [src/*.va]
   files are the rest of the package module and group with it. A plain
   directory module keeps the old shape: every [.va] file in it, with
   [index.va] primary when present. *)
let group_for_directory ~target ~literal ~dir =
  if Sys.file_exists (Filename.concat dir "va.toml") then
    match Driver_package_model.resolve_root ~target dir with
    | Error msg -> Error msg
    | Ok pkg -> (
        match (pkg.pentry, pkg.pbin) with
        | None, None ->
            Error
              (Printf.sprintf
                 "error[E0202]: import \"%s\" names the package at %s, but \
                  that package has no entry file. Create main.va beside its \
                  va.toml, or set `entry = \"...\"` (and `bin = \"...\"` for a \
                  program) in that va.toml"
                 literal pkg.proot)
        | Some primary, _ | None, Some primary ->
            let root = Driver_package_model.canonical dir in
            let entry_dir = Filename.dirname primary in
            let flat_src =
              if entry_dir = root || entry_dir = Filename.concat root "src" then
                dir_va_files (Filename.concat root "src")
              else []
            in
            let candidates =
              List.sort_uniq String.compare
                (primary :: (stem_variant_files ~target primary @ flat_src))
            in
            group_of_candidates ~explicit:primary ~target ~literal
              ~primary_hint:(Some primary) candidates)
  else
    group_of_candidates ~target ~literal
      ~primary_hint:(Some (Filename.concat dir "index.va"))
      (dir_va_files dir)

(* Group around an already resolved file: entry points, dependency
   roots, and stdlib packages gain their target variants the same way
   a relative import does. The named file itself is explicit and is
   never suffix-filtered, whatever its name looks like: the stem is
   the whole file name, so [15_freestanding.va] groups with
   [15_freestanding_linux.va], not with a module called [15]. *)
let group_for_path ~target path =
  if not (Sys.file_exists path) then Ok None
  else
    let dir = Filename.dirname path in
    let stem = Filename.chop_suffix (Filename.basename path) ".va" in
    let candidates =
      List.filter
        (fun candidate ->
          let base = Filename.basename candidate in
          base = stem ^ ".va"
          ||
          match Discovery.classify target candidate with
          | Discovery.Targeted { stem = s; _ }
          | Discovery.Near_miss { stem = s; _ } ->
              s = stem
          | Discovery.Generic | Discovery.Not_va -> false)
        (dir_va_files dir)
    in
    let candidates =
      if
        List.exists
          (fun c ->
            Driver_modules.normalize_path c = Driver_modules.normalize_path path)
          candidates
      then
        (* Keep the spelling the user typed for the explicit file. *)
        List.map
          (fun c ->
            if
              Driver_modules.normalize_path c
              = Driver_modules.normalize_path path
            then path
            else c)
          candidates
      else path :: candidates
    in
    group_of_candidates ~explicit:path ~target ~literal:path
      ~primary_hint:(Some path) candidates

let resolve_module_group ~target ?(alias_sanctioned = false) ~from_file literal
    =
  if
    Driver_modules.import_escape_error ~alias_sanctioned ~from_file literal
    <> None
  then Ok None
  else
    let dir = Filename.dirname from_file in
    let path = Filename.concat dir literal in
    if Filename.check_suffix literal ".va" then
      match Discovery.classify target path with
      | Discovery.Targeted { selected = false; stem } ->
          Error
            (Printf.sprintf
               "error[E0202]: %s is excluded for target %s by its file name \
                suffix. Import the module by its stem (\"%s\") so each target \
                selects its own variant"
               path
               (Target.target_name target)
               (Filename.concat (Filename.dirname literal) stem))
      | _ -> group_for_path ~target path
    else if Sys.file_exists path && Sys.is_directory path then
      if Driver_modules.is_file (path ^ ".va") then
        Error
          (Driver_modules.ambiguous_error literal
             (Driver_modules.normalize_path (path ^ ".va"))
             path)
      else group_for_directory ~target ~literal ~dir:path
    else
      group_for_stem ~target ~literal ~dir:(Filename.dirname path)
        ~stem:(Filename.basename path)

let emit_group_warnings ?config warning_sink warnings =
  List.iter
    (fun text ->
      match warning_sink with
      | Some sink ->
          if not (List.exists (fun (seen, _, _) -> seen = text) !sink) then
            sink := !sink @ [ (text, 0, 1) ]
      | None -> (
          match config with
          | Some { Cli.message_format = `Json; _ } -> prerr_endline text
          | Some c -> Driver_style.print_diagnostic c.Cli.color text
          | None -> Driver_style.print_diagnostic `Auto text))
    warnings

let top_level_names (file : Va_syntax.Ast.file) =
  List.filter_map
    (fun (item : Va_syntax.Ast.item) ->
      match item.idesc with
      | Va_syntax.Ast.Item_fn { fname; _ } -> Some fname.name
      | Va_syntax.Ast.Item_struct { sname; _ } -> Some sname.name
      | Va_syntax.Ast.Item_enum { ename; _ } -> Some ename.name
      | Va_syntax.Ast.Item_type_alias { tname; _ } -> Some tname.name
      | Va_syntax.Ast.Item_binding
          { bpattern = { pat_desc = Va_syntax.Ast.Pat_name id; _ }; _ } ->
          Some id.name
      | Va_syntax.Ast.Item_binding _ | Va_syntax.Ast.Item_test _
      | Va_syntax.Ast.Item_comptime _ | Va_syntax.Ast.Item_invalid ->
          None)
    file.fitems

(* A target-suffixed file that also selects with a top-level builtin
   branch is selecting twice; one of the two mechanisms is dead weight
   and they can disagree. *)
let redundant_selection_warning target path source =
  match Discovery.classify target path with
  | Discovery.Targeted { selected = true; _ } ->
      let parsed, _ = Va_syntax.Parser.parse_file_recover target source in
      let rec expr_mentions_fact (e : Va_syntax.Ast.expr) =
        match e.edesc with
        | Va_syntax.Ast.Expr_name path -> (
            match List.map (fun (i : Va_syntax.Ast.ident) -> i.name) path with
            | "builtin" :: ("os" | "arch") :: _ -> true
            | _ -> false)
        | Va_syntax.Ast.Expr_binary (_, a, b) ->
            expr_mentions_fact a || expr_mentions_fact b
        | Va_syntax.Ast.Expr_unary (_, a) -> expr_mentions_fact a
        | Va_syntax.Ast.Expr_field (a, field) -> (
            match a.edesc with
            | Va_syntax.Ast.Expr_name [ { name = "builtin"; _ } ] ->
                field.name = "os" || field.name = "arch"
            | _ -> expr_mentions_fact a)
        | Va_syntax.Ast.Expr_call (a, _) -> expr_mentions_fact a
        | _ -> false
      in
      if
        List.exists
          (fun (item : Va_syntax.Ast.item) ->
            match item.idesc with
            | Va_syntax.Ast.Item_comptime
                (_, { edesc = Va_syntax.Ast.Expr_if ife; _ }) ->
                expr_mentions_fact ife.if_cond
            | _ -> false)
          parsed.fitems
      then
        Some
          (Printf.sprintf
             "warning[L0003]: %s is already selected by its file name suffix \
              for this target, and it also selects declarations with a \
              top-level builtin branch. Keep one mechanism: the suffix, or a \
              generic file with the branch"
             path)
      else None
  | Discovery.Generic | Discovery.Targeted _ | Discovery.Near_miss _
  | Discovery.Not_va ->
      None

(* Expand a module file to its selected group (generic plus target
   variants) as one concatenated module source. Each selected file is
   parsed on its own first, so a syntax error names its own file;
   excluded files are never read. Duplicate top-level names across
   selected files are reported with both files. *)
let expand_module_group ?config ?source_cache ?warning_sink ~read_source ~target
    ~file ~group source =
  emit_group_warnings ?config warning_sink group.group_warnings;
  (* Diagnostics name files the way the module was reached: a
     relative entry path keeps variant paths relative, an absolute
     one keeps them absolute. *)
  let display path =
    if Filename.is_relative file then
      let cwd = Sys.getcwd () ^ "/" in
      if String.starts_with ~prefix:cwd path then
        String.sub path (String.length cwd)
          (String.length path - String.length cwd)
      else path
    else path
  in
  let read path =
    match source_cache with
    | Some cache -> (
        match Hashtbl.find_opt cache path with
        | Some text -> Ok text
        | None -> (
            match read_source path with
            | Ok text ->
                Hashtbl.replace cache path text;
                Ok text
            | Error _ as e -> e))
    | None ->
        let same =
          path = file
          ||
          match (Unix.realpath path, Unix.realpath file) with
          | a, b -> a = b
          | exception Unix.Unix_error _ -> false
        in
        if same then Ok source else read_source path
  in
  let rec collect acc seen = function
    | [] -> Ok (List.rev acc)
    | path :: rest -> (
        match read path with
        | Error _ as e -> e
        | Ok text -> (
            let parsed, diags =
              Va_syntax.Parser.parse_file_recover target text
            in
            let errors =
              List.filter
                (fun (d : Diagnostic.t) -> d.severity = Diagnostic.Error)
                diags
            in
            if errors <> [] then
              Error
                (Driver_diag.format_diagnostics ?config ~file:path ~source:text
                   errors)
            else
              let duplicate =
                List.find_map
                  (fun name ->
                    match List.assoc_opt name seen with
                    | Some other when other <> path -> Some (name, other)
                    | _ -> None)
                  (top_level_names parsed)
              in
              match duplicate with
              | Some (name, other) ->
                  Error
                    (Printf.sprintf
                       "error[E0201]: duplicate declaration of `%s`: it is \
                        declared in both %s and %s, and both files are \
                        selected for target %s as one module. Rename one, or \
                        move one behind a different target suffix"
                       name other path
                       (Target.target_name target))
              | None ->
                  let seen =
                    List.map (fun n -> (n, path)) (top_level_names parsed)
                    @ seen
                  in
                  (match redundant_selection_warning target path text with
                  | Some warning ->
                      emit_group_warnings ?config warning_sink [ warning ]
                  | None -> ());
                  collect ((path, text) :: acc) seen rest))
  in
  match collect [] [] group.files with
  | Error _ as e -> e
  | Ok parts ->
      let _, segments =
        List.fold_left
          (fun (offset, acc) (path, text) ->
            ( offset + String.length text + 1,
              {
                Driver_diag.seg_file = display path;
                seg_source = text;
                seg_start = offset;
              }
              :: acc ))
          (0, []) parts
      in
      Ok
        ( String.concat "\n" (List.map (fun (_, text) -> text) parts),
          List.rev segments )
