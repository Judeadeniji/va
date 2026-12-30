(* Local registry publishing. No hosted VA registry exists yet, so
   [va publish] writes to a local registry directory with layout
   <registry>/<name>/<version>/va.toml + .va sources, and
   [va publish --dry-run] only validates and lists the package.

   The published artifact is the reachable set, not the whole tree:
   [va.toml], the entry/bin files the package model resolves, the flat
   [src/*.va] package-module files that group with the entry, target
   variants of every reached file, and everything those files import
   from inside the package, transitively. Tests, examples, nested
   packages, and other unreachable files stay out. The artifact list
   is sorted by relative path and the reported hash is taken over
   exactly that set, so a dry run and the publish after it agree. *)

(* Artifact hash over the exact file set being published: (relative
   path, content) pairs framed by path and length, sorted by path so
   collection order cannot change the result. A dry run and the
   publish after it hash the same set and report the same hash. *)
let artifact_hash files =
  let files = List.sort (fun (a, _) (b, _) -> String.compare a b) files in
  Driver_package_ops.sha256_hex
    (String.concat ""
       (List.map
          (fun (rel, text) ->
            Printf.sprintf "%s\x00%d\x00%s" rel (String.length text) text)
          files))

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let write_file path text =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)

let mkdir_p dir =
  let rec go path =
    if path = "" || path = "." || Sys.file_exists path then ()
    else (
      go (Filename.dirname path);
      try Sys.mkdir path 0o755 with Sys_error _ -> ())
  in
  go dir

let is_file path = Sys.file_exists path && not (Sys.is_directory path)

let relative root path =
  let prefix = root ^ Filename.dir_sep in
  if String.starts_with ~prefix path then
    String.sub path (String.length prefix)
      (String.length path - String.length prefix)
  else Filename.basename path

let dir_va_files dir =
  match Sys.readdir dir with
  | exception Sys_error _ -> []
  | entries ->
      Array.to_list entries
      |> List.filter (fun e -> Filename.check_suffix e ".va")
      |> List.sort String.compare
      |> List.map (Filename.concat dir)

(* Target variants of a reached file belong to the artifact for every
   target, not just the host: a consumer on another OS selects them. *)
let stem_variant_files path =
  let dir = Filename.dirname path in
  let stem = Filename.chop_suffix (Filename.basename path) ".va" in
  List.filter
    (fun candidate ->
      let base = Filename.basename candidate in
      base = stem ^ ".va"
      ||
      match Discovery.classify Va_base.Target.default candidate with
      | Discovery.Targeted { stem = s; _ } | Discovery.Near_miss { stem = s; _ }
        ->
          s = stem
      | Discovery.Generic | Discovery.Not_va -> false)
    (dir_va_files dir)

(* Imports under every target's facts, so an import behind a
   [builtin.os] branch for another platform is still reachable. *)
let imports_union source =
  let open Va_base.Target in
  let targets =
    List.concat_map
      (fun os ->
        List.map
          (fun arch -> { default with os; arch; abi = default_abi os })
          all_arch)
      all_os
    @ [
        { default with endian = Big };
        { default with ptr_bits = 32 };
        { default with ptr_bits = 64 };
      ]
  in
  List.sort_uniq String.compare
    (List.concat_map
       (fun target -> Driver_modules.imports_of_source target source)
       targets)

(* Collect the reachable artifact as sorted relative paths. *)
let collect_artifact ~root ~manifest ~entry ~bin =
  let root = Driver_package_model.canonical root in
  let seen = ref [] (* (canonical path, relative path) *) in
  let queue = ref [] in
  let failure = ref None in
  let fail msg = if !failure = None then failure := Some msg in
  let nested_package_of path =
    let rec go dir =
      if dir = root || not (Driver_package_model.within ~root dir) then None
      else if Sys.file_exists (Filename.concat dir "va.toml") then Some dir
      else go (Filename.dirname dir)
    in
    go (Filename.dirname path)
  in
  let add_file ?(expand = true) path =
    if !failure = None then
      let canonical = Driver_package_model.canonical path in
      if not (Driver_package_model.within ~root canonical) then
        fail
          (Printf.sprintf
             "error: %s is outside the package at %s, so it cannot be \
              published with it. Move the file inside the package, or declare \
              it as a dependency in va.toml"
             path root)
      else
        match nested_package_of canonical with
        | Some nested ->
            fail
              (Printf.sprintf
                 "error: %s belongs to the nested package at %s, so publishing \
                  %s would swallow a separate package. Publish the nested \
                  package on its own and depend on it from va.toml, or move \
                  the file out of the nested package"
                 canonical nested root)
        | None -> (
            let rel = relative root canonical in
            let same_file =
              List.find_opt (fun (seen_path, _) -> seen_path = canonical) !seen
            in
            let same_rel =
              List.find_opt
                (fun (_, seen_rel) ->
                  String.lowercase_ascii seen_rel = String.lowercase_ascii rel)
                !seen
            in
            match (same_file, same_rel) with
            | Some (_, seen_rel), _ when seen_rel <> rel ->
                fail
                  (Printf.sprintf
                     "error: %s and %s are the same file reached by two paths, \
                      so the published artifact would contain it twice under \
                      different names. Keep one path (remove the link or the \
                      duplicate import) and publish again"
                     seen_rel rel)
            | _, Some (seen_path, seen_rel) when seen_path <> canonical ->
                fail
                  (Printf.sprintf
                     "error: %s and %s would both be published as %s, so the \
                      artifact is ambiguous. Rename one of them and publish \
                      again"
                     seen_path canonical seen_rel)
            | Some _, _ -> ()
            | None, _ ->
                seen := (canonical, rel) :: !seen;
                if expand && Filename.check_suffix canonical ".va" then
                  queue := canonical :: !queue)
  in
  let dep_names =
    List.map
      (fun (dep : Driver_package.dep) -> dep.dname)
      manifest.Driver_package.mall_deps
  in
  let resolve_import ~from_file literal =
    let head =
      match String.split_on_char '/' literal with h :: _ -> h | [] -> literal
    in
    if
      (not (String.starts_with ~prefix:"." literal))
      && (List.mem head Driver_modules.stdlib_names || List.mem head dep_names)
    then [] (* standard library or declared dependency: not ours to ship *)
    else if Filename.is_relative literal = false then (
      fail
        (Printf.sprintf
           "error: import \"%s\" in %s is an absolute path, so the package \
            cannot be published. Import a file inside the package or a \
            dependency from va.toml"
           literal from_file);
      [])
    else
      let base = Filename.concat (Filename.dirname from_file) literal in
      let with_ext = base ^ ".va" in
      let index = Filename.concat base "index.va" in
      if is_file base && Filename.check_suffix base ".va" then [ base ]
      else if is_file with_ext && is_file index then (
        fail
          (Driver_modules.ambiguous_error literal
             (Driver_package_model.canonical with_ext)
             (Driver_package_model.canonical index));
        [])
      else if is_file with_ext then [ with_ext ]
      else if Sys.file_exists base && Sys.is_directory base then
        if Sys.file_exists (Filename.concat base "va.toml") then
          if Driver_package_model.canonical base = root then
            List.filter_map Fun.id [ entry; bin ]
          else (
            fail
              (Printf.sprintf
                 "error: import \"%s\" in %s reaches the nested package at %s, \
                  so publishing would swallow a separate package. Declare it \
                  as a dependency in va.toml and import it by name"
                 literal from_file base);
            [])
        else dir_va_files base
      else if is_file index then [ index ]
      else (
        fail
          (Printf.sprintf
             "error: import \"%s\" in %s does not resolve to a file inside the \
              package, so the published artifact would be missing code it \
              needs. Fix the import, or declare the code as a dependency in \
              va.toml"
             literal from_file);
        [])
  in
  add_file ~expand:false (Filename.concat root "va.toml");
  (match entry with
  | Some entry ->
      add_file entry;
      (* Flat [src/*.va] code groups with an entry beside [va.toml]
         (or inside [src/] itself) as one package module, so it is
         reachable even where nothing imports it by name. *)
      let entry_dir = Filename.dirname entry in
      if entry_dir = root || entry_dir = Filename.concat root "src" then
        List.iter add_file (dir_va_files (Filename.concat root "src"))
  | None -> ());
  (match bin with Some bin -> add_file bin | None -> ());
  let rec drain () =
    match !queue with
    | [] -> ()
    | path :: rest ->
        queue := rest;
        if !failure = None then (
          List.iter add_file (stem_variant_files path);
          match read_file path with
          | Error msg -> fail msg
          | Ok source ->
              List.iter
                (fun literal ->
                  List.iter add_file (resolve_import ~from_file:path literal))
                (imports_union source));
        drain ()
  in
  drain ();
  match !failure with
  | Some msg -> Error msg
  | None -> Ok (List.sort String.compare (List.map (fun (_, rel) -> rel) !seen))

let read_artifact root rel_paths =
  List.fold_left
    (fun acc rel ->
      Result.bind acc (fun files ->
          Result.map
            (fun text -> (rel, text) :: files)
            (read_file (Filename.concat root rel))))
    (Ok []) rel_paths
  |> Result.map List.rev

(* Hash of what already sits in a registry slot, framed exactly like a
   fresh artifact so identical and conflicting duplicates differ. *)
let existing_artifact_hash dest =
  let rec collect dir acc =
    match Sys.readdir dir with
    | exception Sys_error _ -> acc
    | entries ->
        Array.fold_left
          (fun acc entry ->
            let path = Filename.concat dir entry in
            if Sys.is_directory path then collect path acc
            else if Filename.check_suffix entry ".va" || entry = "va.toml" then
              path :: acc
            else acc)
          acc entries
  in
  if is_file dest then None
  else
    Some
      (artifact_hash
         (List.map
            (fun path ->
              ( relative dest path,
                match read_file path with Ok text -> text | Error _ -> "" ))
            (collect dest [])))

let remove_tree path =
  ignore
    (Sys.command
       ("rm -rf " ^ Driver_package.shell_quote path ^ " >/dev/null 2>&1"))

let write_artifact base files =
  try
    List.iter
      (fun (rel, text) ->
        let target = Filename.concat base rel in
        mkdir_p (Filename.dirname target);
        write_file target text)
      files;
    Ok ()
  with Sys_error msg -> Error msg

let publish ~cwd ~dry_run ~registry =
  match Driver_package.find_manifest_from cwd with
  | None -> Error "error: no va.toml found (run inside a package)"
  | Some manifest_path -> (
      let root = Filename.dirname manifest_path in
      match Driver_package.parse_manifest manifest_path with
      | Error msg -> Error msg
      | Ok (manifest, parse_errors) -> (
          match Driver_package_ops.validate root manifest parse_errors with
          | _ :: _ as errors -> Error (String.concat "\n" errors)
          | [] -> (
              match (manifest.mname, manifest.mversion) with
              | None, _ ->
                  Error
                    "error: va.toml needs a package name before publishing, \
                     for example name = \"my-package\""
              | _, None ->
                  Error
                    "error: va.toml needs a package version before publishing, \
                     for example version = \"0.1.0\""
              | Some name, Some version -> (
                  if not (Driver_package.valid_package_name name) then
                    Error
                      (Printf.sprintf "error: invalid package name `%s`" name)
                  else if not (Driver_package.version_satisfies version version)
                  then
                    Error
                      (Printf.sprintf
                         "error: version `%s` in va.toml is not a valid \
                          version number like \"0.1.0\""
                         version)
                  else
                    match Driver_package_model.resolve_root root with
                    | Error msg -> Error msg
                    | Ok pkg -> (
                        match (pkg.pentry, pkg.pbin) with
                        | None, None ->
                            Error
                              "error: no package entry found to publish. \
                               Create main.va (program) or lib.va (library) \
                               beside va.toml, or set `entry = \"...\"` in \
                               va.toml"
                        | entry, bin -> (
                            match
                              Result.bind
                                (collect_artifact ~root:pkg.proot ~manifest
                                   ~entry ~bin)
                                (read_artifact pkg.proot)
                            with
                            | Error msg -> Error msg
                            | Ok files ->
                                let hash = artifact_hash files in
                                let registry_dir =
                                  match registry with
                                  | Some dir -> dir
                                  | None -> Driver_package.registry_dir root
                                in
                                let dest =
                                  Filename.concat
                                    (Filename.concat registry_dir name)
                                    version
                                in
                                let http =
                                  Driver_package.is_http_registry registry_dir
                                in
                                if (not http) && Sys.file_exists dest then
                                  (* Duplicate slot: reject whether the
                                     content matches (already published)
                                     or conflicts, in dry runs too, so a
                                     dry run predicts the publish. *)
                                  match existing_artifact_hash dest with
                                  | Some existing when existing = hash ->
                                      Error
                                        (Printf.sprintf
                                           "error: %s %s is already in the \
                                            local registry at %s with the same \
                                            hash %s. Bump the version in \
                                            va.toml to publish a new one"
                                           name version dest hash)
                                  | _ ->
                                      Error
                                        (Printf.sprintf
                                           "error: %s %s is already in the \
                                            local registry at %s with \
                                            different content (this package \
                                            hashes to %s), so publishing would \
                                            silently replace a released \
                                            version. Bump the version in \
                                            va.toml to publish a new one"
                                           name version dest hash)
                                else if dry_run then
                                  Ok
                                    (Printf.sprintf
                                       "dry run: would publish %s %s (%d \
                                        files, hash %s) to %s\n\
                                        %s"
                                       name version (List.length files) hash
                                       (if http then
                                          registry_dir ^ "/pkg/" ^ name ^ "/"
                                          ^ version ^ ".tar.gz"
                                        else dest)
                                       (String.concat "\n" (List.map fst files)))
                                else if http then (
                                  let staging =
                                    Filename.temp_file "va-publish" ""
                                  in
                                  let archive = staging ^ ".tar.gz" in
                                  let stage_dir = staging ^ "-dir" in
                                  let url =
                                    registry_dir ^ "/pkg/" ^ name ^ "/"
                                    ^ version ^ ".tar.gz"
                                  in
                                  let result =
                                    Result.bind (write_artifact stage_dir files)
                                      (fun () ->
                                        if
                                          Sys.command
                                            (Printf.sprintf
                                               "tar -czf %s -C %s . && curl \
                                                -fsS -T %s %s >/dev/null 2>&1"
                                               (Driver_package.shell_quote
                                                  archive)
                                               (Driver_package.shell_quote
                                                  stage_dir)
                                               (Driver_package.shell_quote
                                                  archive)
                                               (Driver_package.shell_quote url))
                                          = 0
                                        then
                                          Ok
                                            (Printf.sprintf
                                               "published %s %s (%d files, \
                                                hash %s) to %s"
                                               name version (List.length files)
                                               hash url)
                                        else
                                          Error
                                            (Printf.sprintf
                                               "error: could not publish %s %s \
                                                to %s. The version may already \
                                                exist there (bump the version \
                                                in va.toml), or the registry \
                                                is unreachable"
                                               name version url))
                                  in
                                  remove_tree stage_dir;
                                  remove_tree archive;
                                  remove_tree staging;
                                  result)
                                else
                                  (* Stage beside the slot and rename, so
                                     a failed write never leaves a partial
                                     version that later looks published. *)
                                  let stage_dir =
                                    Printf.sprintf "%s.tmp-%d" dest
                                      (Unix.getpid ())
                                  in
                                  mkdir_p (Filename.dirname dest);
                                  remove_tree stage_dir;
                                  let result =
                                    Result.bind (write_artifact stage_dir files)
                                      (fun () ->
                                        if Sys.file_exists dest then
                                          Error
                                            (Printf.sprintf
                                               "error: %s %s appeared in the \
                                                local registry at %s while \
                                                publishing. Bump the version \
                                                in va.toml to publish a new \
                                                one"
                                               name version dest)
                                        else
                                          try
                                            Unix.rename stage_dir dest;
                                            Ok
                                              (Printf.sprintf
                                                 "published %s %s (%d files, \
                                                  hash %s) to %s"
                                                 name version
                                                 (List.length files) hash dest)
                                          with Unix.Unix_error (err, _, _) ->
                                            Error
                                              (Printf.sprintf
                                                 "error: could not publish %s \
                                                  %s to %s: %s"
                                                 name version dest
                                                 (Unix.error_message err)))
                                  in
                                  (match result with
                                  | Error _ -> remove_tree stage_dir
                                  | Ok _ -> ());
                                  result))))))
