(* Package management (D-MOD-5, ecosystem docs): va.toml manifest
   parsing with duplicate-alias and edition checks, SemVer requirement
   checks against path dependencies, [native] libs, va.lock lockfile
   with content hashes, and va add/remove/update for path deps.
   Registry access defers: no registry exists yet, so version-only
   dependencies without a path are diagnosed, never silently dropped. *)

type dep = {
  dname : string;
  dpath : string option;
  dversion_req : string option;
  dgit : string option;
  drev : string option;
  durl : string option;
  dsha256 : string option;
}

type manifest = {
  mname : string option;
  mversion : string option;
  medition : string option;
  mdeps : dep list;
  mnative_libs : string list;
}

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let write_file path text =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)

let quoted_values text =
  let parts = String.split_on_char '"' text in
  let rec go acc = function
    | _ :: v :: rest -> go (v :: acc) rest
    | _ -> List.rev acc
  in
  go [] parts

let extract_key value key =
  let parts = String.split_on_char '"' value in
  let rec go = function
    | a :: b :: rest ->
        let a = String.trim a in
        if
          String.ends_with ~suffix:(key ^ " =") a
          || String.ends_with ~suffix:(key ^ "=") a
        then Some b
        else go (b :: rest)
    | _ -> None
  in
  go parts

let parse_manifest_text text =
  let section = ref "" in
  let name = ref None in
  let version = ref None in
  let edition = ref None in
  let deps = ref [] in
  let native_libs = ref [] in
  let errors = ref [] in
  List.iter
    (fun raw ->
      let line = String.trim raw in
      if line = "" || String.starts_with ~prefix:"#" line then ()
      else if String.starts_with ~prefix:"[" line then section := line
      else
        match String.split_on_char '=' line with
        | key :: rest -> (
            let key = String.trim key in
            let value = String.concat "=" rest in
            if !section = "[dependencies]" then (
              if List.exists (fun d -> d.dname = key) !deps then
                errors :=
                  Printf.sprintf
                    "error[E0202]: duplicate dependency alias `%s` in va.toml"
                    key
                  :: !errors;
              let path =
                match extract_key value "path" with
                | Some _ as p -> p
                | None -> (
                    if String.contains value '{' then None
                    else
                      match quoted_values value with
                      | v :: _ -> Some v
                      | [] -> None)
              in
              let known =
                [
                  "path";
                  "version";
                  "git";
                  "rev";
                  "tag";
                  "branch";
                  "url";
                  "sha256";
                ]
              in
              (if String.contains value '{' then
                 let inner =
                   match
                     (String.index_opt value '{', String.rindex_opt value '}')
                   with
                   | Some a, Some b when b > a ->
                       String.sub value (a + 1) (b - a - 1)
                   | _ -> ""
                 in
                 List.iter
                   (fun part ->
                     match String.split_on_char '=' part with
                     | k :: _ ->
                         let k = String.trim k in
                         if k <> "" && not (List.mem k known) then
                           errors :=
                             Printf.sprintf
                               "error[E0202]: dependency `%s` has unknown key \
                                `%s` in va.toml. Known keys: %s"
                               key k (String.concat ", " known)
                             :: !errors
                     | [] -> ())
                   (String.split_on_char ',' inner));
              deps :=
                {
                  dname = key;
                  dpath = path;
                  dversion_req = extract_key value "version";
                  dgit = extract_key value "git";
                  drev =
                    (match extract_key value "rev" with
                    | Some _ as r -> r
                    | None -> (
                        match extract_key value "tag" with
                        | Some _ as r -> r
                        | None -> extract_key value "branch"));
                  durl = extract_key value "url";
                  dsha256 = extract_key value "sha256";
                }
                :: !deps)
            else if !section = "[native]" && key = "libs" then
              native_libs := quoted_values value
            else if !section = "" || !section = "[package]" then
              match (key, quoted_values value) with
              | "name", v :: _ -> name := Some v
              | "version", v :: _ -> version := Some v
              | "edition", v :: _ -> edition := Some v
              | _ -> ())
        | [] -> ())
    (String.split_on_char '\n' text);
  ( {
      mname = !name;
      mversion = !version;
      medition = !edition;
      mdeps = List.rev !deps;
      mnative_libs = !native_libs;
    },
    List.rev !errors )

let parse_manifest path =
  match read_file path with
  | Error msg -> Error msg
  | Ok text -> Ok (parse_manifest_text text)

let parse_semver text =
  match String.split_on_char '.' (String.trim text) with
  | [ a; b; c ] -> (
      try Some (int_of_string a, int_of_string b, int_of_string c)
      with Failure _ -> None)
  | [ a; b ] -> (
      try Some (int_of_string a, int_of_string b, 0) with Failure _ -> None)
  | [ a ] -> ( try Some (int_of_string a, 0, 0) with Failure _ -> None)
  | _ -> None

(* Requirement forms: "1.2.3" exact-ish caret semantics (>=1.2.3 <2.0.0),
   "^1.2", "~1.2.3" (>=1.2.3 <1.3.0), ">=1.2.3", "=1.2.3". *)
let version_satisfies req version =
  let req = String.trim req in
  let op, rest =
    if String.starts_with ~prefix:">=" req then
      (">=", String.sub req 2 (String.length req - 2))
    else if String.starts_with ~prefix:"^" req then
      ("^", String.sub req 1 (String.length req - 1))
    else if String.starts_with ~prefix:"~" req then
      ("~", String.sub req 1 (String.length req - 1))
    else if String.starts_with ~prefix:"=" req then
      ("=", String.sub req 1 (String.length req - 1))
    else ("^", req)
  in
  match (parse_semver rest, parse_semver version) with
  | Some (ra, rb, rc), Some (a, b, c) -> (
      let cmp = compare (a, b, c) (ra, rb, rc) in
      match op with
      | "=" -> cmp = 0
      | ">=" -> cmp >= 0
      | "~" -> cmp >= 0 && a = ra && b = rb
      | _ -> cmp >= 0 && a = ra)
  | _ -> false

let supported_editions = [ "2026" ]

let dep_manifest_version root dep =
  match dep.dpath with
  | None -> None
  | Some path -> (
      let candidate = Filename.concat (Filename.concat root path) "va.toml" in
      match parse_manifest candidate with
      | Ok (m, _) -> m.mversion
      | Error _ -> None)

(* Validate a manifest: duplicates (from parse), edition, version
   requirements against path dep manifests, registry deferral. *)
let validate root manifest parse_errors =
  let errors = ref parse_errors in
  (match manifest.medition with
  | Some edition when not (List.mem edition supported_editions) ->
      errors :=
        Printf.sprintf
          "error[E0202]: unsupported edition \"%s\" in va.toml. Supported \
           editions: %s"
          edition
          (String.concat ", " supported_editions)
        :: !errors
  | _ -> ());
  List.iter
    (fun dep ->
      match (dep.dpath, dep.dgit, dep.dversion_req) with
      | None, None, Some _ when dep.durl = None ->
          errors :=
            Printf.sprintf
              "error[E0202]: dependency `%s` has a version requirement but no \
               path: the VA registry does not exist yet, use a path dependency"
              dep.dname
            :: !errors
      | (None, Some _, _ | None, None, None) when dep.durl <> None ->
          let fetched =
            Filename.concat (Filename.concat root ".va-deps") dep.dname
          in
          if not (Sys.file_exists fetched) then
            errors :=
              Printf.sprintf
                "error[E0202]: dependency `%s` has not been fetched yet. Run \
                 `va update` in the package directory to download it"
                dep.dname
              :: !errors
      | Some _, _, Some req -> (
          match dep_manifest_version root dep with
          | Some version when not (version_satisfies req version) ->
              errors :=
                Printf.sprintf
                  "error[E0202]: dependency `%s` requires version %s but the \
                   path dependency provides %s"
                  dep.dname req version
                :: !errors
          | _ -> ())
      | _ -> ())
    manifest.mdeps;
  List.rev !errors

let hash_tree root =
  let rec collect dir acc =
    match Sys.readdir dir with
    | exception Sys_error _ -> acc
    | entries ->
        Array.fold_left
          (fun acc entry ->
            if entry = "_build" || entry = ".git" then acc
            else
              let path = Filename.concat dir entry in
              if Sys.is_directory path then collect path acc
              else if Filename.check_suffix entry ".va" || entry = "va.toml"
              then path :: acc
              else acc)
          acc entries
  in
  let files = List.sort compare (collect root []) in
  let relative path =
    let prefix = root ^ Filename.dir_sep in
    if String.starts_with ~prefix path then
      String.sub path (String.length prefix)
        (String.length path - String.length prefix)
    else Filename.basename path
  in
  let digest = Digest.string (String.concat "\n" (List.map relative files)) in
  let digest =
    List.fold_left
      (fun acc path ->
        match read_file path with
        | Ok text -> Digest.string (acc ^ Digest.to_hex (Digest.string text))
        | Error _ -> acc)
      (Digest.to_hex digest) files
  in
  Digest.to_hex (Digest.string digest)

let shell_quote text =
  "'" ^ String.concat "'\\''" (String.split_on_char '\'' text) ^ "'"

let run_cmd cmd =
  let status = Sys.command (cmd ^ " >/dev/null 2>&1") in
  status = 0

(* Fetch git and tarball dependencies into [.va-deps/<name>]. Fetching
   happens only in [va update]/[va add]; builds read the fetched tree
   offline. *)
let fetch_dep root dep =
  let dest = Filename.concat (Filename.concat root ".va-deps") dep.dname in
  match (dep.dgit, dep.durl) with
  | Some url, _ ->
      let ok =
        if Sys.file_exists (Filename.concat dest ".git") then
          run_cmd
            (Printf.sprintf "git -C %s fetch --quiet --tags origin"
               (shell_quote dest))
        else
          run_cmd
            (Printf.sprintf "mkdir -p %s && git clone --quiet %s %s"
               (shell_quote (Filename.dirname dest))
               (shell_quote url) (shell_quote dest))
      in
      if not ok then
        Error
          (Printf.sprintf
             "error[E0202]: could not fetch git dependency `%s` from %s. Check \
              the URL and your network connection, then run `va update` again"
             dep.dname url)
      else
        let checkout =
          match dep.drev with
          | Some rev ->
              run_cmd
                (Printf.sprintf "git -C %s checkout --quiet %s"
                   (shell_quote dest) (shell_quote rev))
          | None -> true
        in
        if checkout then Ok ()
        else
          Error
            (Printf.sprintf
               "error[E0202]: git dependency `%s` has no revision `%s`. Check \
                the rev, tag, or branch in va.toml"
               dep.dname
               (Option.value dep.drev ~default:""))
  | None, Some url ->
      let archive = dest ^ ".tar.gz" in
      let ok =
        run_cmd
          (Printf.sprintf "mkdir -p %s && curl -fsSL -o %s %s"
             (shell_quote (Filename.dirname dest))
             (shell_quote archive) (shell_quote url))
      in
      if not ok then
        Error
          (Printf.sprintf
             "error[E0202]: could not download dependency `%s` from %s. Check \
              the URL and your network connection, then run `va update` again"
             dep.dname url)
      else
        let hash_ok =
          match dep.dsha256 with
          | None -> true
          | Some expected ->
              run_cmd
                (Printf.sprintf "echo %s | sha256sum -c -"
                   (shell_quote (expected ^ "  " ^ archive)))
        in
        if not hash_ok then
          Error
            (Printf.sprintf
               "error[E0202]: downloaded dependency `%s` does not match the \
                sha256 in va.toml, so it was not unpacked. The archive may \
                have changed or been corrupted"
               dep.dname)
        else if
          run_cmd
            (Printf.sprintf
               "rm -rf %s && mkdir -p %s && tar -xzf %s -C %s \
                --strip-components=1"
               (shell_quote dest) (shell_quote dest) (shell_quote archive)
               (shell_quote dest))
        then Ok ()
        else
          Error
            (Printf.sprintf
               "error[E0202]: could not unpack dependency `%s` (expected a \
                .tar.gz archive with one top-level directory)"
               dep.dname)
  | None, None -> Ok ()

let fetch_all root manifest =
  List.fold_left
    (fun acc dep ->
      match acc with Error _ -> acc | Ok () -> fetch_dep root dep)
    (Ok ()) manifest.mdeps

let lockfile_text root manifest =
  let lines =
    List.map
      (fun dep ->
        let version =
          Option.value (dep_manifest_version root dep) ~default:"0.0.0"
        in
        let fetched =
          Filename.concat (Filename.concat root ".va-deps") dep.dname
        in
        let hash, source =
          match dep.dpath with
          | Some path -> (hash_tree (Filename.concat root path), path)
          | None -> (
              match (dep.dgit, dep.durl) with
              | Some url, _ ->
                  ( hash_tree fetched,
                    "git:" ^ url
                    ^ match dep.drev with Some r -> "@" ^ r | None -> "" )
              | None, Some url ->
                  ( hash_tree fetched,
                    "url:" ^ url
                    ^ match dep.dsha256 with Some h -> "#" ^ h | None -> "" )
              | None, None -> ("none", "-"))
        in
        Printf.sprintf "%s %s %s %s" dep.dname version source hash)
      manifest.mdeps
  in
  "# va.lock - generated by va update; do not edit\n" ^ String.concat "\n" lines
  ^ if lines = [] then "" else "\n"

let write_lockfile manifest_path =
  let root = Filename.dirname manifest_path in
  match parse_manifest manifest_path with
  | Error msg -> Error msg
  | Ok (manifest, parse_errors) -> (
      match fetch_all root manifest with
      | Error msg -> Error msg
      | Ok () -> (
          match validate root manifest parse_errors with
          | [] ->
              write_file
                (Filename.concat root "va.lock")
                (lockfile_text root manifest);
              Ok manifest
          | errors -> Error (String.concat "\n" errors)))

let verify_lockfile manifest_path =
  let root = Filename.dirname manifest_path in
  let lock = Filename.concat root "va.lock" in
  if not (Sys.file_exists lock) then Ok ()
  else
    match (parse_manifest manifest_path, read_file lock) with
    | Ok (manifest, _), Ok locked ->
        if locked = lockfile_text root manifest then Ok ()
        else
          Error
            "error[E0202]: va.lock is stale; run `va update` to refresh \
             dependency hashes"
    | Error msg, _ -> Error msg
    | _, Error msg -> Error msg

let find_manifest_from cwd =
  let rec go dir depth =
    if depth > 8 then None
    else
      let candidate = Filename.concat dir "va.toml" in
      if Sys.file_exists candidate then Some candidate
      else
        let parent = Filename.dirname dir in
        if parent = dir then None else go parent (depth + 1)
  in
  go cwd 0

let valid_package_name name =
  String.length name > 0
  && String.for_all
       (fun c ->
         (c >= 'a' && c <= 'z')
         || (c >= 'A' && c <= 'Z')
         || (c >= '0' && c <= '9')
         || c = '-' || c = '_')
       name

(* va add NAME PATH / va remove NAME / va update, run in a package dir. *)
let add_dep cwd name path =
  if not (valid_package_name name) then
    Error (Printf.sprintf "error: invalid package name `%s`" name)
  else
    match find_manifest_from cwd with
    | None -> Error "error: no va.toml found (run inside a package)"
    | Some manifest_path -> (
        match parse_manifest manifest_path with
        | Error msg -> Error msg
        | Ok (manifest, _) -> (
            if List.exists (fun d -> d.dname = name) manifest.mdeps then
              Error
                (Printf.sprintf "error: dependency `%s` already in va.toml" name)
            else
              match read_file manifest_path with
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
                  write_file manifest_path text;
                  match write_lockfile manifest_path with
                  | Ok _ -> Ok ("added " ^ String.trim entry)
                  | Error msg ->
                      write_file manifest_path original_text;
                      Error msg)))

let remove_dep cwd name =
  match find_manifest_from cwd with
  | None -> Error "error: no va.toml found (run inside a package)"
  | Some manifest_path -> (
      match read_file manifest_path with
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
            write_file manifest_path (String.concat "\n" kept);
            match write_lockfile manifest_path with
            | Ok _ -> Ok (Printf.sprintf "removed %s" name)
            | Error msg -> Error msg))

let update cwd =
  match find_manifest_from cwd with
  | None -> Error "error: no va.toml found (run inside a package)"
  | Some manifest_path -> (
      match write_lockfile manifest_path with
      | Ok manifest ->
          Ok
            (Printf.sprintf "locked %d dependencies in va.lock"
               (List.length manifest.mdeps))
      | Error msg -> Error msg)
