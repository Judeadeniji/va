module Family = Va_base.Lint_family

type t = (string * Family.level) list

let default =
  List.map (fun f -> (f.Family.fname, f.Family.fdefault)) Family.families

let set levels name level =
  if name = Family.group_name then List.map (fun (n, _) -> (n, level)) levels
  else List.map (fun (n, l) -> if n = name then (n, level) else (n, l)) levels

let of_manifest entries =
  List.fold_left
    (fun levels (name, level) -> set levels name level)
    default entries

let cli_entry value =
  let prefixes =
    [
      ("no-", Family.Allow);
      ("allow-", Family.Allow);
      ("warn-", Family.Warn);
      ("deny-", Family.Deny);
      ("forbid-", Family.Forbid);
    ]
  in
  match
    List.find_map
      (fun (prefix, level) ->
        if String.starts_with ~prefix value then
          Some
            ( String.sub value (String.length prefix)
                (String.length value - String.length prefix),
              level )
        else None)
      prefixes
  with
  | Some (name, level) when Family.is_known_name name -> Some (name, level)
  | Some _ -> None
  | None ->
      if Family.is_known_name value then Some (value, Family.Warn) else None

let apply_cli levels values =
  List.fold_left
    (fun levels value ->
      match cli_entry value with
      | Some (name, level) -> set levels name level
      | None -> levels)
    levels values

let cli_only values = apply_cli default values

let level_of levels name =
  Option.value (List.assoc_opt name levels) ~default:Family.Warn

let fingerprint levels =
  String.concat ","
    (List.map
       (fun (name, level) -> name ^ "=" ^ Family.level_to_string level)
       levels)

let of_manifest_text text =
  let manifest, errors = Driver_package.parse_manifest_text text in
  match errors with
  | [] -> Ok (of_manifest manifest.Driver_package.mlint)
  | first :: _ -> Error first

let for_file path =
  match Driver_package_model.nearest_manifest path with
  | None -> Ok default
  | Some manifest_path -> (
      match Driver_package.parse_manifest manifest_path with
      | Error msg -> Error msg
      | Ok (manifest, errors) -> (
          match errors with
          | [] -> Ok (of_manifest manifest.Driver_package.mlint)
          | first :: _ -> Error first))

let for_file_with_cli path values =
  Result.map (fun levels -> apply_cli levels values) (for_file path)
