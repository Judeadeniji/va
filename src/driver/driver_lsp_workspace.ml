(* Workspace discovery for references and rename. See the .mli. *)

let max_files = 4000
let max_depth = 16
let max_file_bytes = 2_000_000
let normalize = Driver_lsp_pos.normalize_path

let is_directory path =
  try (Unix.stat path).Unix.st_kind = Unix.S_DIR
  with Unix.Unix_error _ -> false

let read_file path =
  try Some (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error _ -> None

let real_key path =
  try Unix.realpath path with Unix.Unix_error _ -> normalize path

(* Simple .gitignore matching: blank lines, comments, and negations are
   skipped (a negation cannot un-ignore here, which only ever makes the
   search narrower, never wrong). A trailing slash means directories
   only, a leading slash anchors the pattern at the .gitignore folder,
   a pattern without a slash matches any path component, and a pattern
   with a slash matches the path relative to that folder or a leading
   directory of it. [*] and [?] do not cross [/]; [**] does. *)
type ignore_rule = { base : string; pattern : string; dir_only : bool }

let glob_match pattern text =
  let lp = String.length pattern and lt = String.length text in
  let rec go pi ti =
    if pi >= lp then ti >= lt
    else if pattern.[pi] = '*' then
      if pi + 1 < lp && pattern.[pi + 1] = '*' then
        (* [**] crosses slashes; a following slash is optional. *)
        let pi' =
          if pi + 2 < lp && pattern.[pi + 2] = '/' then pi + 3 else pi + 2
        in
        let rec try_from ti = go pi' ti || (ti < lt && try_from (ti + 1)) in
        try_from ti
      else
        let rec try_from ti =
          go (pi + 1) ti || (ti < lt && text.[ti] <> '/' && try_from (ti + 1))
        in
        try_from ti
    else if ti >= lt then false
    else if pattern.[pi] = '?' then text.[ti] <> '/' && go (pi + 1) (ti + 1)
    else pattern.[pi] = text.[ti] && go (pi + 1) (ti + 1)
  in
  go 0 0

let parse_ignore ~base text =
  String.split_on_char '\n' text
  |> List.filter_map (fun line ->
      let line = String.trim line in
      if line = "" || line.[0] = '#' || line.[0] = '!' then None
      else
        let dir_only =
          String.length line > 1 && line.[String.length line - 1] = '/'
        in
        let pattern =
          if dir_only then String.sub line 0 (String.length line - 1) else line
        in
        let pattern =
          if String.starts_with ~prefix:"/" pattern then
            String.sub pattern 1 (String.length pattern - 1)
          else pattern
        in
        if pattern = "" then None else Some { base; pattern; dir_only })

let relative_to ~base path =
  let base = normalize base and path = normalize path in
  if path = base then Some ""
  else if String.starts_with ~prefix:(base ^ "/") path then
    Some
      (String.sub path
         (String.length base + 1)
         (String.length path - String.length base - 1))
  else None

let ignored rules ~is_dir path =
  List.exists
    (fun rule ->
      ((not rule.dir_only) || is_dir)
      &&
      match relative_to ~base:rule.base path with
      | None | Some "" -> false
      | Some rel ->
          if String.contains rule.pattern '/' then
            glob_match rule.pattern rel || glob_match (rule.pattern ^ "/**") rel
          else
            String.split_on_char '/' rel
            |> List.exists (glob_match rule.pattern))
    rules

let skipped_dir name =
  List.mem name [ "_build"; ".git"; ".hg"; ".svn"; "node_modules" ]
  || (String.length name > 1 && name.[0] = '.')

let manifest_dir_of file =
  let rec go dir depth =
    if depth > 12 then None
    else if Sys.file_exists (Filename.concat dir "va.toml") then Some dir
    else
      let parent = Filename.dirname dir in
      if parent = dir then None else go parent (depth + 1)
  in
  go (Filename.dirname file) 0

let path_dep_dirs manifest_dir =
  match
    Driver_package.parse_manifest (Filename.concat manifest_dir "va.toml")
  with
  | Error _ -> []
  | Ok (manifest, _) ->
      manifest.Driver_package.mall_deps
      |> List.filter_map (fun dep -> dep.Driver_package.dpath)
      |> List.map (fun rel ->
          if Filename.is_relative rel then Filename.concat manifest_dir rel
          else rel)
      |> List.filter is_directory

let candidate_files ~roots ~documents ~defining_path ~cursor_path =
  let open_by_key =
    documents
    |> List.filter_map (fun (uri, text) ->
        let path = Driver_lsp_pos.path_of_uri uri in
        if String.starts_with ~prefix:"file://" uri then
          Some (real_key path, (uri, text))
        else None)
  in
  let manifest_dirs =
    [ defining_path; cursor_path ]
    |> List.filter_map manifest_dir_of
    |> List.sort_uniq compare
  in
  let search_roots =
    let from_roots =
      roots
      |> List.map (fun root ->
          if is_directory root then root else Filename.dirname root)
      |> List.filter is_directory
    in
    let from_manifests =
      manifest_dirs @ List.concat_map path_dep_dirs manifest_dirs
    in
    let fallback =
      if from_roots = [] && from_manifests = [] then
        [ Filename.dirname defining_path; Filename.dirname cursor_path ]
        |> List.filter is_directory
      else []
    in
    from_roots @ from_manifests @ fallback
    |> List.map normalize |> List.sort_uniq compare
    (* A root inside another root adds nothing. *)
    |> List.filter (fun root ->
        not
          (List.exists
             (fun other ->
               other <> root && String.starts_with ~prefix:(other ^ "/") root)
             (from_roots @ from_manifests @ fallback |> List.map normalize)))
  in
  let found = ref [] in
  let seen = Hashtbl.create 256 in
  let add path =
    let key = real_key path in
    if (not (Hashtbl.mem seen key)) && List.length !found < max_files then (
      Hashtbl.add seen key ();
      match List.assoc_opt key open_by_key with
      | Some pair -> found := (normalize path, pair) :: !found
      | None -> (
          match read_file path with
          | Some text ->
              found :=
                (normalize path, (Driver_lsp_pos.uri_of_path path, text))
                :: !found
          | None -> ()))
  in
  let rec walk rules depth dir =
    if depth > max_depth || List.length !found >= max_files then ()
    else
      let rules =
        match read_file (Filename.concat dir ".gitignore") with
        | Some text -> parse_ignore ~base:dir text @ rules
        | None -> rules
      in
      let entries =
        try Sys.readdir dir |> Array.to_list |> List.sort compare
        with Sys_error _ -> []
      in
      List.iter
        (fun name ->
          let path = Filename.concat dir name in
          match try Some (Unix.lstat path) with Unix.Unix_error _ -> None with
          | None -> ()
          | Some stat -> (
              match stat.Unix.st_kind with
              | Unix.S_DIR ->
                  if
                    (not (skipped_dir name))
                    && not (ignored rules ~is_dir:true path)
                  then walk rules (depth + 1) path
              | Unix.S_REG ->
                  if
                    Filename.check_suffix name ".va"
                    && stat.Unix.st_size <= max_file_bytes
                    && not (ignored rules ~is_dir:false path)
                  then add path
              | Unix.S_LNK ->
                  (* Follow a linked file, never a linked directory:
                     that is where walk cycles live. *)
                  if Filename.check_suffix name ".va" && not (is_directory path)
                  then add path
              | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> ()))
        entries
  in
  List.iter (walk [] 0) search_roots;
  (* The defining and cursor files belong in the set even when an
     ignore rule or a root boundary would leave them out, and open
     buffers belong even when they live outside every root. *)
  List.iter
    (fun path ->
      if path <> "" && Filename.check_suffix path ".va" then add path)
    [ defining_path; cursor_path ];
  List.iter
    (fun (uri, text) ->
      let path = Driver_lsp_pos.path_of_uri uri in
      if Filename.check_suffix path ".va" then
        let key = real_key path in
        if not (Hashtbl.mem seen key) then (
          Hashtbl.add seen key ();
          found := (normalize path, (uri, text)) :: !found))
    documents;
  !found |> List.sort (fun (a, _) (b, _) -> compare a b) |> List.map snd
