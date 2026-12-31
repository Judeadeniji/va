type kind = File | Folder | Package

type selection = {
  kinds : kind list;
  files : string list;
  roots : string list;
  errors : string list;
  skipped_symlinks : string list;
  batch : bool;
  package_root : string option;
}

let missing_message path =
  "error: no such file or directory: " ^ path
  ^ ". Check the path, or pass a .va file, a directory, or no path to use the \
     current package"

let canonical path =
  try Unix.realpath path
  with Unix.Unix_error _ ->
    if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path
    else path

let is_dir path = try Sys.is_directory path with Sys_error _ -> false
let exists path = try Sys.file_exists path with Sys_error _ -> false

let is_symlink path =
  try (Unix.lstat path).Unix.st_kind = Unix.S_LNK
  with Unix.Unix_error _ -> false

(* Glob: [*]/[?] within a component, [**] across components. *)
let glob_match pattern path =
  let lp = String.length pattern and ls = String.length path in
  let memo = Hashtbl.create 64 in
  let rec go i j =
    match Hashtbl.find_opt memo (i, j) with
    | Some r -> r
    | None ->
        let r =
          if i >= lp then j >= ls
          else if pattern.[i] = '*' && i + 1 < lp && pattern.[i + 1] = '*' then
            (* [**] optionally eats a following slash too. *)
            let rest =
              if i + 2 < lp && pattern.[i + 2] = '/' then i + 3 else i + 2
            in
            go rest j || (j < ls && go i (j + 1))
          else if pattern.[i] = '*' then
            go (i + 1) j || (j < ls && path.[j] <> '/' && go i (j + 1))
          else if pattern.[i] = '?' then
            j < ls && path.[j] <> '/' && go (i + 1) (j + 1)
          else j < ls && pattern.[i] = path.[j] && go (i + 1) (j + 1)
        in
        Hashtbl.replace memo (i, j) r;
        r
  in
  go 0 0

(* A [files]/gitignore pattern matches a relative path directly, as a
   directory prefix, or (when it contains no slash) as any component. *)
let pattern_matches pattern rel =
  let pattern =
    if String.starts_with ~prefix:"/" pattern then
      String.sub pattern 1 (String.length pattern - 1)
    else pattern
  in
  let pattern =
    if String.ends_with ~suffix:"/" pattern then
      String.sub pattern 0 (String.length pattern - 1)
    else pattern
  in
  if pattern = "" then false
  else if glob_match pattern rel then true
  else if glob_match (pattern ^ "/**") rel then true
  else if not (String.contains pattern '/') then
    List.exists (glob_match pattern) (String.split_on_char '/' rel)
  else false

type ignore_rule = { base : string; pattern : string; negated : bool }

let read_lines path =
  try
    In_channel.with_open_bin path In_channel.input_all
    |> String.split_on_char '\n'
  with Sys_error _ -> []

let ignore_rules_of_dir dir =
  let file = Filename.concat dir ".gitignore" in
  if not (exists file) then []
  else
    List.filter_map
      (fun line ->
        let line = String.trim line in
        if line = "" || String.starts_with ~prefix:"#" line then None
        else if String.starts_with ~prefix:"!" line then
          Some
            {
              base = canonical dir;
              pattern = String.sub line 1 (String.length line - 1);
              negated = true;
            }
        else Some { base = canonical dir; pattern = line; negated = false })
      (read_lines file)

let relative_to ~base path =
  let base = canonical base and path = canonical path in
  if path = base then Some ""
  else if String.starts_with ~prefix:(base ^ "/") path then
    Some
      (String.sub path
         (String.length base + 1)
         (String.length path - String.length base - 1))
  else None

let ignored rules path =
  List.fold_left
    (fun acc rule ->
      match relative_to ~base:rule.base path with
      | Some rel when rel <> "" && pattern_matches rule.pattern rel ->
          not rule.negated
      | _ -> acc)
    false rules

(* Ancestor [.gitignore] files apply to an explicitly named directory,
   up to the repository or package boundary. *)
let ancestor_rules dir =
  let rec go dir acc =
    let acc = ignore_rules_of_dir dir @ acc in
    if
      exists (Filename.concat dir ".git")
      || exists (Filename.concat dir "va.toml")
    then acc
    else
      let parent = Filename.dirname dir in
      if parent = dir then acc else go parent acc
  in
  go (canonical dir) []

type package_files = { include_ : string list; exclude : string list }

let package_files_of root =
  match Driver_package.parse_manifest (Filename.concat root "va.toml") with
  | Ok (manifest, []) ->
      Ok
        {
          include_ = manifest.Driver_package.mfiles_include;
          exclude = manifest.Driver_package.mfiles_exclude;
        }
  | Ok (_, first :: _) -> Error first
  | Error msg -> Error msg

let files_allow package root path =
  match relative_to ~base:root path with
  | None -> true
  | Some rel ->
      (package.include_ = []
      || List.exists (fun p -> pattern_matches p rel) package.include_)
      && not (List.exists (fun p -> pattern_matches p rel) package.exclude)

let build_dirs = [ "_build"; "target"; "node_modules"; ".va-cache" ]

(* Traverse [dir] (display spelling) collecting [.va] files. [root] is
   the traversal root: nested package roots below it are boundaries,
   the root itself may be a package. *)
let traverse ~dir ~package ~package_root =
  let files = ref [] in
  let skipped = ref [] in
  let rec walk rules display =
    let rules = rules @ ignore_rules_of_dir display in
    let names =
      try Sys.readdir display |> Array.to_list |> List.sort String.compare
      with Sys_error _ -> []
    in
    List.iter
      (fun name ->
        if String.starts_with ~prefix:"." name then ()
        else
          let child = Filename.concat display name in
          if is_dir child then
            if List.mem name build_dirs then ()
            else if is_symlink child then skipped := child :: !skipped
            else if exists (Filename.concat child "va.toml") then
              (* Nested package: its own selection, never swept up. *)
              ()
            else if ignored rules child then ()
            else walk rules child
          else if Filename.check_suffix name ".va" then
            if ignored rules child then ()
            else
              match (package, package_root) with
              | Some package, Some root ->
                  if files_allow package root child then
                    files := child :: !files
              | _ -> files := child :: !files)
      names
  in
  walk (ancestor_rules dir) dir;
  (List.rev !files, List.rev !skipped)

let dedupe_sort paths =
  let by_canonical = Hashtbl.create 64 in
  List.iter
    (fun path ->
      let key = canonical path in
      match Hashtbl.find_opt by_canonical key with
      | Some existing
        when String.length existing < String.length path
             || (String.length existing = String.length path && existing <= path)
        ->
          ()
      | _ -> Hashtbl.replace by_canonical key path)
    paths;
  Hashtbl.fold (fun key display acc -> (key, display) :: acc) by_canonical []
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  |> List.map snd

let package_entry dir =
  match Driver_package_model.resolve_root dir with
  | Ok pkg -> (
      match pkg.Driver_package_model.pentry with
      | Some _ as entry -> entry
      | None -> pkg.Driver_package_model.pbin)
  | Error _ -> None

(* Package selection: traversal of the package root for [files], the
   declared entry as the analysis root. *)
let select_package ~command root =
  match package_files_of root with
  | Error msg -> Error msg
  | Ok package ->
      let files, skipped =
        traverse ~dir:root ~package:(Some package) ~package_root:(Some root)
      in
      let entry = package_entry root in
      let files =
        match entry with
        | Some entry
          when not (List.mem (canonical entry) (List.map canonical files)) ->
            (* The declared entry is selected even when [files] patterns
               or gitignore would leave it out. *)
            entry :: files
        | _ -> files
      in
      let roots =
        match (command, entry) with
        | ("check" | "lex"), Some entry -> [ entry ]
        | ("check" | "lex"), None -> []
        | _ -> files
      in
      Ok
        {
          kinds = [ Package ];
          files = dedupe_sort files;
          roots = dedupe_sort roots;
          errors = [];
          skipped_symlinks = skipped;
          batch = true;
          package_root = Some (canonical root);
        }

let nearest_package_root () =
  Option.map Filename.dirname
    (Driver_package_model.nearest_manifest
       (Filename.concat (Sys.getcwd ()) "_.va"))

let no_package_error command =
  "error: no va.toml found in this directory or any parent, so `va " ^ command
  ^ "` has no package to select. Pass a path, for example `va " ^ command
  ^ " main.va`, or create va.toml (see `va init`)"

let select ~command ~paths =
  match paths with
  | [] -> (
      match nearest_package_root () with
      | None -> Error (no_package_error command)
      | Some root -> select_package ~command root)
  | _ -> (
      let files = ref [] in
      let roots = ref [] in
      let errors = ref [] in
      let skipped = ref [] in
      let batch = ref (List.length paths > 1) in
      let kinds = ref [] in
      let add_kind kind =
        if not (List.mem kind !kinds) then kinds := !kinds @ [ kind ]
      in
      let package_root = ref None in
      let fatal = ref None in
      let add_package root =
        match select_package ~command root with
        | Error msg -> fatal := Some msg
        | Ok selection ->
            files := selection.files @ !files;
            roots := selection.roots @ !roots;
            skipped := selection.skipped_symlinks @ !skipped;
            add_kind Package;
            batch := true;
            package_root := selection.package_root
      in
      List.iter
        (fun path ->
          if path = "." then (
            match nearest_package_root () with
            | Some root -> add_package root
            | None ->
                let found, skip =
                  traverse ~dir:path ~package:None ~package_root:None
                in
                files := found @ !files;
                roots := found @ !roots;
                skipped := skip @ !skipped;
                add_kind Folder;
                batch := true)
          else if not (exists path) then
            errors := missing_message path :: !errors
          else if is_dir path then (
            if exists (Filename.concat path "va.toml") then add_package path
            else
              let package, package_root =
                match
                  Driver_package_model.nearest_manifest
                    (Filename.concat (canonical path) "_.va")
                with
                | Some manifest -> (
                    let root = Filename.dirname manifest in
                    match package_files_of root with
                    | Ok package -> (Some package, Some root)
                    | Error _ -> (None, None))
                | None -> (None, None)
              in
              let found, skip = traverse ~dir:path ~package ~package_root in
              files := found @ !files;
              roots := found @ !roots;
              skipped := skip @ !skipped;
              add_kind Folder;
              batch := true)
          else if
            Filename.check_suffix path ".va"
            || Filename.basename path = "va.toml"
          then (
            add_kind File;
            files := path :: !files;
            roots := path :: !roots)
          else
            errors :=
              ("error: " ^ path
             ^ " is not a VA source file. Pass a .va file, a directory, or no \
                path to use the current package")
              :: !errors)
        paths;
      match !fatal with
      | Some msg -> Error msg
      | None ->
          Ok
            {
              kinds = !kinds;
              files = dedupe_sort !files;
              roots = dedupe_sort !roots;
              errors = List.rev !errors;
              skipped_symlinks = dedupe_sort !skipped;
              batch = !batch;
              package_root = !package_root;
            })
