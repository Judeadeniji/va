(* Local registry publishing. No hosted VA registry exists yet, so
   [va publish] writes to a local registry directory with layout
   <registry>/<name>/<version>/va.toml + .va sources, and
   [va publish --dry-run] only validates and lists the package. *)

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

let collect_files root =
  let rec go dir acc =
    match Sys.readdir dir with
    | exception Sys_error _ -> acc
    | entries ->
        Array.fold_left
          (fun acc entry ->
            if List.mem entry [ "_build"; ".git"; ".va-deps"; "registry" ] then
              acc
            else
              let path = Filename.concat dir entry in
              if Sys.is_directory path then go path acc
              else if Filename.check_suffix entry ".va" || entry = "va.toml"
              then path :: acc
              else acc)
          acc entries
  in
  List.sort compare (go root [])

let relative root path =
  let prefix = root ^ Filename.dir_sep in
  if String.starts_with ~prefix path then
    String.sub path (String.length prefix)
      (String.length path - String.length prefix)
  else Filename.basename path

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
                     for example name = \"my-package\" under [package]"
              | _, None ->
                  Error
                    "error: va.toml needs a package version before publishing, \
                     for example version = \"0.1.0\" under [package]"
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
                    let entry =
                      List.find_opt Sys.file_exists
                        [
                          Filename.concat root "src/lib.va";
                          Filename.concat root "src/main.va";
                          Filename.concat root "index.va";
                        ]
                    in
                    match entry with
                    | None ->
                        Error
                          "error: no package entry found to publish. Create \
                           src/lib.va (library) or src/main.va (program)"
                    | Some _ ->
                        let files = collect_files root in
                        let hash = Driver_package_ops.hash_tree root in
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
                        if
                          (not dry_run)
                          && Driver_package.is_http_registry registry_dir
                        then (
                          let staging = Filename.temp_file "va-publish" "" in
                          let archive = staging ^ ".tar.gz" in
                          let stage_dir = staging ^ "-dir" in
                          List.iter
                            (fun file ->
                              let rel = relative root file in
                              let target = Filename.concat stage_dir rel in
                              mkdir_p (Filename.dirname target);
                              match read_file file with
                              | Ok text -> write_file target text
                              | Error _ -> ())
                            files;
                          let url =
                            registry_dir ^ "/pkg/" ^ name ^ "/" ^ version
                            ^ ".tar.gz"
                          in
                          let ok =
                            Sys.command
                              (Printf.sprintf
                                 "tar -czf %s -C %s . && curl -fsS -T %s %s \
                                  >/dev/null 2>&1"
                                 (Driver_package.shell_quote archive)
                                 (Driver_package.shell_quote stage_dir)
                                 (Driver_package.shell_quote archive)
                                 (Driver_package.shell_quote url))
                            = 0
                          in
                          if ok then
                            Ok
                              (Printf.sprintf
                                 "published %s %s (%d files, hash %s) to %s"
                                 name version (List.length files) hash url)
                          else
                            Error
                              (Printf.sprintf
                                 "error: could not publish %s %s to %s. \
                                  The                                   \
                                  version may already exist there (bump \
                                  the                                   \
                                  version in va.toml), or the registry \
                                  is                                   \
                                  unreachable"
                                 name version url))
                        else if dry_run then
                          Ok
                            (Printf.sprintf
                               "dry run: would publish %s %s (%d files, hash \
                                %s) to %s\n\
                                %s"
                               name version (List.length files) hash dest
                               (String.concat "\n"
                                  (List.map (relative root) files)))
                        else if Sys.file_exists dest then
                          Error
                            (Printf.sprintf
                               "error: %s %s is already in the local registry \
                                at %s. Bump the version in va.toml to publish \
                                a new one"
                               name version dest)
                        else (
                          List.iter
                            (fun file ->
                              let rel = relative root file in
                              let target = Filename.concat dest rel in
                              mkdir_p (Filename.dirname target);
                              match read_file file with
                              | Ok text -> write_file target text
                              | Error _ -> ())
                            files;
                          Ok
                            (Printf.sprintf
                               "published %s %s (%d files, hash %s) to %s" name
                               version (List.length files) hash dest))))))
