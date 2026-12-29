(* va add NAME PATH / va remove NAME / va update, run in a package dir. *)
let add_dep cwd name path =
  if not (Driver_package.valid_package_name name) then
    Error (Printf.sprintf "error: invalid package name `%s`" name)
  else
    match Driver_package.find_manifest_from cwd with
    | None -> Error "error: no va.toml found (run inside a package)"
    | Some manifest_path -> (
        match Driver_package.parse_manifest manifest_path with
        | Error msg -> Error msg
        | Ok (manifest, _) -> (
            if
              List.exists
                (fun d -> d.Driver_package.dname = name)
                manifest.Driver_package.mdeps
            then
              Error
                (Printf.sprintf "error: dependency `%s` already in va.toml" name)
            else
              match Driver_package.read_file manifest_path with
              | Error msg -> Error msg
              | Ok original_text -> (
                  let text = original_text in
                  let entry =
                    if
                      String.ends_with ~suffix:".git" path
                      || String.starts_with ~prefix:"git@" path
                    then Printf.sprintf "%s = { git = \"%s\" }\n" name path
                    else if
                      String.starts_with ~prefix:"https://" path
                      || String.starts_with ~prefix:"http://" path
                    then Printf.sprintf "%s = { url = \"%s\" }\n" name path
                    else Printf.sprintf "%s = { path = \"%s\" }\n" name path
                  in
                  let text =
                    if String.contains text '[' then
                      let marker = "[dependencies]" in
                      match
                        let idx = ref None in
                        let n = String.length text in
                        let m = String.length marker in
                        for i = 0 to n - m do
                          if !idx = None && String.sub text i m = marker then
                            idx := Some (i + m)
                        done;
                        !idx
                      with
                      | Some pos ->
                          String.sub text 0 pos ^ "\n" ^ entry
                          ^ String.sub text pos (String.length text - pos)
                      | None -> text ^ "\n[dependencies]\n" ^ entry
                    else text ^ "\n[dependencies]\n" ^ entry
                  in
                  Driver_package.write_file manifest_path text;
                  match Driver_package.write_lockfile manifest_path with
                  | Ok _ -> Ok ("added " ^ String.trim entry)
                  | Error msg ->
                      Driver_package.write_file manifest_path original_text;
                      Error msg)))

let remove_dep cwd name =
  match Driver_package.find_manifest_from cwd with
  | None -> Error "error: no va.toml found (run inside a package)"
  | Some manifest_path -> (
      match Driver_package.read_file manifest_path with
      | Error msg -> Error msg
      | Ok text ->
          let section = ref "" in
          let removed = ref false in
          let kept =
            List.filter
              (fun raw ->
                let line = String.trim raw in
                if String.starts_with ~prefix:"[" line then section := line;
                if !section = "[dependencies]" then
                  match String.split_on_char '=' line with
                  | key :: _ when String.trim key = name ->
                      removed := true;
                      false
                  | _ -> true
                else true)
              (String.split_on_char '\n' text)
          in
          if not !removed then
            Error (Printf.sprintf "error: dependency `%s` not in va.toml" name)
          else (
            Driver_package.write_file manifest_path (String.concat "\n" kept);
            match Driver_package.write_lockfile manifest_path with
            | Ok _ -> Ok (Printf.sprintf "removed %s" name)
            | Error msg -> Error msg))

let update cwd =
  match Driver_package.find_manifest_from cwd with
  | None -> Error "error: no va.toml found (run inside a package)"
  | Some manifest_path -> (
      match Driver_package.write_lockfile manifest_path with
      | Ok manifest ->
          Ok
            (Printf.sprintf "locked %d dependencies in va.lock"
               (List.length manifest.Driver_package.mdeps))
      | Error msg -> Error msg)
