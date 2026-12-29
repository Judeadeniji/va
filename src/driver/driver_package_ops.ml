(* Package operations: registry resolution, validation, fetching,
   SHA-256 hashes, va.lock, va add/remove/update. Parsing: Driver_package. *)

open Driver_package

let supported_editions = [ "2026" ]
let run_cmd cmd = Sys.command (cmd ^ " >/dev/null 2>&1") = 0
let errorf fmt = Printf.ksprintf (fun msg -> Error msg) fmt

(* Hosted registry (tools/registry_server.py): GET <registry>/index/<name>
   lists versions; GET <registry>/pkg/<name>/<version>.tar.gz is the
   archive, cached under .va-deps/registry/<name>-<version>. *)
let resolve_http_registry_dep root dep req base_url =
  let cache_root = Filename.concat root ".va-deps/registry" in
  let index_file = Filename.temp_file "va-index" ".txt" in
  if
    not
      (run_cmd
         (Printf.sprintf "curl -fsSL -o %s %s" (shell_quote index_file)
            (shell_quote (base_url ^ "/index/" ^ dep.dname))))
  then None
  else
    match read_file index_file with
    | Error _ -> None
    | Ok text -> (
        let versions =
          String.split_on_char '\n' text
          |> List.map String.trim
          |> List.filter (fun v -> v <> "" && version_satisfies req v)
          |> List.sort (fun a b -> compare_versions b a)
        in
        match versions with
        | [] -> None
        | version :: _ ->
            let dest = Filename.concat cache_root (dep.dname ^ "-" ^ version) in
            if Sys.file_exists (Filename.concat dest "va.toml") then Some dest
            else
              let archive = dest ^ ".tar.gz" in
              let ok =
                run_cmd
                  (Printf.sprintf
                     "mkdir -p %s %s && curl -fsSL -o %s %s && tar -xzf %s -C \
                      %s"
                     (shell_quote cache_root) (shell_quote dest)
                     (shell_quote archive)
                     (shell_quote
                        (base_url ^ "/pkg/" ^ dep.dname ^ "/" ^ version
                       ^ ".tar.gz"))
                     (shell_quote archive) (shell_quote dest))
              in
              if ok && Sys.file_exists (Filename.concat dest "va.toml") then
                Some dest
              else None)

let resolve_registry_dep root dep =
  match dep.dversion_req with
  | None -> None
  | Some req -> (
      let registry = registry_dir root in
      if is_http_registry registry then
        resolve_http_registry_dep root dep req registry
      else
        let base = Filename.concat registry dep.dname in
        match Sys.readdir base with
        | exception Sys_error _ -> None
        | entries -> (
            let candidates =
              Array.to_list entries
              |> List.filter_map (fun version ->
                  if version_satisfies req version then
                    let path = Filename.concat base version in
                    if Sys.file_exists (Filename.concat path "va.toml") then
                      Some (version, path)
                    else None
                  else None)
              |> List.sort (fun (a, _) (b, _) -> compare_versions b a)
            in
            match candidates with (_, path) :: _ -> Some path | [] -> None))

let dep_dir root dep =
  Filename.concat (Filename.concat root ".va-deps") dep.dname

let dep_manifest_version root dep =
  let dir =
    match dep.dpath with
    | Some path -> Some (Filename.concat root path)
    | None ->
        if dep.dgit <> None || dep.durl <> None then Some (dep_dir root dep)
        else resolve_registry_dep root dep
  in
  Option.bind dir (fun dir ->
      match parse_manifest (Filename.concat dir "va.toml") with
      | Ok (m, _) -> m.mversion
      | Error _ -> None)

let validate root manifest parse_errors =
  let errors = ref parse_errors in
  let push fmt = Printf.ksprintf (fun msg -> errors := msg :: !errors) fmt in
  (match manifest.medition with
  | Some edition when not (List.mem edition supported_editions) ->
      push
        "error[E0202]: unsupported edition \"%s\" in va.toml. Supported \
         editions: %s"
        edition
        (String.concat ", " supported_editions)
  | _ -> ());
  (match manifest.mversion with
  | Some version when not (version_satisfies version version) ->
      push
        "error[E0202]: version \"%s\" in va.toml is not a valid version number \
         like \"0.1.0\""
        version
  | _ -> ());
  List.iter
    (fun dep ->
      errors := dep_pin_errors dep @ !errors;
      (match dep.dversion_req with
      | Some req when not (valid_version_req req) ->
          push
            "error[E0202]: dependency `%s` has version requirement \"%s\" in \
             va.toml, which is not a version requirement like \"^1.2.3\", \
             \"~1.2.3\", or \">=1.2.3\""
            dep.dname req
      | _ -> ());
      match dep.dpath with
      | Some path -> (
          let dir = Filename.concat root path in
          if not (Sys.file_exists dir) then
            push
              "error[E0202]: dependency `%s` points at path \"%s\" in va.toml, \
               but that directory does not exist. Fix the path or remove the \
               dependency"
              dep.dname path
          else
            match (dep.dversion_req, dep_manifest_version root dep) with
            | Some req, Some version when not (version_satisfies req version) ->
                push
                  "error[E0202]: dependency `%s` requires version %s but the \
                   path dependency provides %s"
                  dep.dname req version
            | _ -> ())
      | None -> (
          if not (List.mem dep manifest.mdeps) then
            (* Other-target dep: path/version shape checked above and it is
               pinned in the lockfile, but it need not be fetched here. *)
            ()
          else if dep.dgit <> None || dep.durl <> None then
            if
              not
                (Sys.file_exists
                   (Filename.concat (Filename.concat root ".va-deps") dep.dname))
            then
              push
                "error[E0202]: dependency `%s` has not been fetched yet. Run \
                 `va update` in the package directory to download it"
                dep.dname
            else ()
          else
            match dep.dversion_req with
            | Some req when resolve_registry_dep root dep = None ->
                push
                  "error[E0202]: dependency `%s` version %s was not found in \
                   the local registry (%s). Publish it there with `va publish \
                   --registry DIR`, set VA_REGISTRY, or use a path dependency"
                  dep.dname req (registry_dir root)
            | _ -> ()))
    manifest.mall_deps;
  List.rev !errors

(* SHA-256 (FIPS 180-4); Digest is MD5 and must not be used for integrity. *)
let sha256_hex text =
  let open Int32 in
  let words hex =
    Array.of_list
      (List.map (fun s -> of_string ("0x" ^ s)) (String.split_on_char ' ' hex))
  in
  let k =
    words
      "428a2f98 71374491 b5c0fbcf e9b5dba5 3956c25b 59f111f1 923f82a4 ab1c5ed5 \
       d807aa98 12835b01 243185be 550c7dc3 72be5d74 80deb1fe 9bdc06a7 c19bf174 \
       e49b69c1 efbe4786 0fc19dc6 240ca1cc 2de92c6f 4a7484aa 5cb0a9dc 76f988da \
       983e5152 a831c66d b00327c8 bf597fc7 c6e00bf3 d5a79147 06ca6351 14292967 \
       27b70a85 2e1b2138 4d2c6dfc 53380d13 650a7354 766a0abb 81c2c92e 92722c85 \
       a2bfe8a1 a81a664b c24b8b70 c76c51a3 d192e819 d6990624 f40e3585 106aa070 \
       19a4c116 1e376c08 2748774c 34b0bcb5 391c0cb3 4ed8aa4a 5b9cca4f 682e6ff3 \
       748f82ee 78a5636f 84c87814 8cc70208 90befffa a4506ceb bef9a3f7 c67178f2"
  in
  let h =
    words
      "6a09e667 bb67ae85 3c6ef372 a54ff53a 510e527f 9b05688c 1f83d9ab 5be0cd19"
  in
  let len = String.length text in
  let padded_len = (len + 9 + 63) / 64 * 64 in
  let msg = Bytes.make padded_len '\x00' in
  Bytes.blit_string text 0 msg 0 len;
  Bytes.set msg len '\x80';
  let bits = Int64.mul (Int64.of_int len) 8L in
  for i = 0 to 7 do
    Bytes.set msg
      (padded_len - 1 - i)
      (Char.chr
         (Int64.to_int
            (Int64.logand (Int64.shift_right_logical bits (8 * i)) 0xffL)))
  done;
  let rotr x n = logor (shift_right_logical x n) (shift_left x (32 - n)) in
  let w = Array.make 64 0l in
  for block = 0 to (padded_len / 64) - 1 do
    for i = 0 to 15 do
      let o = (block * 64) + (i * 4) in
      w.(i) <-
        List.fold_left
          (fun acc j ->
            logor (shift_left acc 8)
              (of_int (Char.code (Bytes.get msg (o + j)))))
          0l [ 0; 1; 2; 3 ]
    done;
    for i = 16 to 63 do
      let s0 =
        logxor
          (logxor (rotr w.(i - 15) 7) (rotr w.(i - 15) 18))
          (shift_right_logical w.(i - 15) 3)
      in
      let s1 =
        logxor
          (logxor (rotr w.(i - 2) 17) (rotr w.(i - 2) 19))
          (shift_right_logical w.(i - 2) 10)
      in
      w.(i) <- add (add (add w.(i - 16) s0) w.(i - 7)) s1
    done;
    let a = ref h.(0) and b = ref h.(1) and c = ref h.(2) and d = ref h.(3) in
    let e = ref h.(4) and f = ref h.(5) and g = ref h.(6) and hh = ref h.(7) in
    for i = 0 to 63 do
      let s1 = logxor (logxor (rotr !e 6) (rotr !e 11)) (rotr !e 25) in
      let ch = logxor (logand !e !f) (logand (lognot !e) !g) in
      let temp1 = add (add (add (add !hh s1) ch) k.(i)) w.(i) in
      let s0 = logxor (logxor (rotr !a 2) (rotr !a 13)) (rotr !a 22) in
      let maj = logxor (logxor (logand !a !b) (logand !a !c)) (logand !b !c) in
      let temp2 = add s0 maj in
      hh := !g;
      g := !f;
      f := !e;
      e := add !d temp1;
      d := !c;
      c := !b;
      b := !a;
      a := add temp1 temp2
    done;
    List.iteri (fun i v -> h.(i) <- add h.(i) !v) [ a; b; c; d; e; f; g; hh ]
  done;
  String.concat "" (Array.to_list (Array.map (Printf.sprintf "%08lx") h))

(* Tree hash: .va files and va.toml, framed by path and length. *)
let hash_tree root =
  let rec collect dir acc =
    match Sys.readdir dir with
    | exception Sys_error _ -> acc
    | entries ->
        Array.fold_left
          (fun acc entry ->
            if List.mem entry [ "_build"; ".git"; ".va-deps" ] then acc
            else
              let path = Filename.concat dir entry in
              if Sys.is_directory path then collect path acc
              else if Filename.check_suffix entry ".va" || entry = "va.toml"
              then path :: acc
              else acc)
          acc entries
  in
  let relative path =
    let prefix = root ^ Filename.dir_sep in
    if String.starts_with ~prefix path then
      String.sub path (String.length prefix)
        (String.length path - String.length prefix)
    else Filename.basename path
  in
  let files =
    List.sort (fun a b -> compare (relative a) (relative b)) (collect root [])
  in
  sha256_hex
    (String.concat ""
       (List.map
          (fun path ->
            let text =
              match read_file path with Ok text -> text | Error _ -> ""
            in
            Printf.sprintf "%s\x00%d\x00%s" (relative path) (String.length text)
              text)
          files))

let capture cmd =
  try
    let ic = Unix.open_process_in (cmd ^ " 2>/dev/null") in
    let out = In_channel.input_all ic in
    match Unix.close_process_in ic with
    | Unix.WEXITED 0 -> Some (String.trim out)
    | _ -> None
  with Unix.Unix_error _ -> None

(* Exact commit checked out for a git dep, recorded in va.lock. *)
let git_resolved_rev dest =
  match
    capture (Printf.sprintf "git -C %s rev-parse HEAD" (shell_quote dest))
  with
  | Some rev
    when String.length rev >= 7
         && String.for_all
              (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
              rev ->
      Some rev
  | _ -> None

let fetch_git root dep url =
  let dest = dep_dir root dep in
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
    errorf
      "error[E0202]: could not fetch git dependency `%s` from %s. Check the \
       URL and your network connection, then run `va update` again"
      dep.dname url
  else
    let pin = match dep.drev with Some _ as r -> r | None -> dep.dbranch in
    match pin with
    | None -> Ok ()
    | Some rev ->
        if
          run_cmd
            (Printf.sprintf "git -C %s checkout --quiet %s" (shell_quote dest)
               (shell_quote rev))
        then Ok ()
        else
          errorf
            "error[E0202]: git dependency `%s` has no revision `%s`. Check the \
             rev or tag in va.toml"
            dep.dname rev

let download_archive root dep url =
  let archive = dep_dir root dep ^ ".tar.gz" in
  if
    run_cmd
      (Printf.sprintf "mkdir -p %s && curl -fsSL -o %s %s"
         (shell_quote (Filename.dirname archive))
         (shell_quote archive) (shell_quote url))
  then
    match read_file archive with
    | Ok content -> Ok (archive, sha256_hex content)
    | Error msg -> Error msg
  else
    errorf
      "error[E0202]: could not download dependency `%s` from %s. Check the URL \
       and your network connection, then run `va update` again"
      dep.dname url

let fetch_url root dep url =
  match download_archive root dep url with
  | Error _ as e -> e
  | Ok (archive, actual_sha) ->
      let expected = Option.map String.lowercase_ascii dep.dsha256 in
      if expected <> Some actual_sha then
        errorf
          "error[E0202]: downloaded dependency `%s` does not match the sha256 \
           in va.toml, so it was not unpacked. The archive may have changed or \
           been corrupted; if the new archive is the one you want, update \
           sha256 to %s"
          dep.dname actual_sha
      else
        let dest = dep_dir root dep in
        if
          run_cmd
            (Printf.sprintf
               "rm -rf %s && mkdir -p %s && tar -xzf %s -C %s \
                --strip-components=1"
               (shell_quote dest) (shell_quote dest) (shell_quote archive)
               (shell_quote dest))
        then Ok ()
        else
          errorf
            "error[E0202]: could not unpack dependency `%s` (expected a \
             .tar.gz archive with one top-level directory)"
            dep.dname

(* Fetch into [.va-deps/<name>] on update/add; unpinned deps refused first. *)
let fetch_dep root dep =
  match dep_pin_errors dep with
  | _ :: _ as errors -> Error (String.concat "\n" errors)
  | [] -> (
      match (dep.dgit, dep.durl) with
      | Some url, _ -> fetch_git root dep url
      | None, Some url -> fetch_url root dep url
      | None, None -> Ok ())

(* Fetch every target's dependencies so the unified lockfile pins code
   that is actually on disk, whichever target is built next. *)
let fetch_all root manifest =
  List.fold_left
    (fun acc dep -> Result.bind acc (fun () -> fetch_dep root dep))
    (Ok ()) manifest.mall_deps

(* va.lock v2: name version source sha256:<tree hash> per dependency;
   git sources record the resolved commit, tarballs the archive hash. *)
let lockfile_text root manifest =
  let lines =
    List.map
      (fun dep ->
        let version =
          Option.value (dep_manifest_version root dep) ~default:"0.0.0"
        in
        let fetched = dep_dir root dep in
        let hash, source =
          match dep.dpath with
          | Some path -> (hash_tree (Filename.concat root path), "path:" ^ path)
          | None -> (
              match (dep.dgit, dep.durl) with
              | Some url, _ ->
                  let rev =
                    Option.value (git_resolved_rev fetched)
                      ~default:"unresolved"
                  in
                  (hash_tree fetched, "git:" ^ url ^ "@" ^ rev)
              | None, Some url ->
                  let archive_sha =
                    match read_file (fetched ^ ".tar.gz") with
                    | Ok content -> sha256_hex content
                    | Error _ -> Option.value dep.dsha256 ~default:"unresolved"
                  in
                  (hash_tree fetched, "url:" ^ url ^ "#sha256:" ^ archive_sha)
              | None, None -> (
                  match resolve_registry_dep root dep with
                  | Some path -> (hash_tree path, "registry:" ^ path)
                  | None -> ("none", "-")))
        in
        Printf.sprintf "%s %s %s sha256:%s%s" dep.dname version source hash
          (match dep.dtarget with
          | Some predicate -> " target:" ^ predicate
          | None -> ""))
      manifest.mall_deps
  in
  "# va.lock v2 - generated by va update; do not edit. Hashes are SHA-256.\n"
  ^ String.concat "\n" lines
  ^ if lines = [] then "" else "\n"

let write_lockfile manifest_path =
  let root = Filename.dirname manifest_path in
  Result.bind (parse_manifest manifest_path) (fun (manifest, parse_errors) ->
      let pin_errors = List.concat_map dep_pin_errors manifest.mall_deps in
      if parse_errors <> [] then Error (String.concat "\n" parse_errors)
      else if pin_errors <> [] then Error (String.concat "\n" pin_errors)
      else
        Result.bind (fetch_all root manifest) (fun () ->
            match validate root manifest [] with
            | _ :: _ as errors -> Error (String.concat "\n" errors)
            | [] -> (
                let unresolved =
                  List.find_opt
                    (fun dep ->
                      dep.dgit <> None
                      && git_resolved_rev (dep_dir root dep) = None)
                    manifest.mall_deps
                in
                match unresolved with
                | Some dep ->
                    errorf
                      "error[E0202]: could not read the checked-out revision \
                       of git dependency `%s`, so va.lock cannot pin it. Run \
                       `va update` again, and check that git is installed"
                      dep.dname
                | None ->
                    write_file
                      (Filename.concat root "va.lock")
                      (lockfile_text root manifest);
                    Ok manifest)))

(* va add/remove/update. Adding a git/tarball dep fetches it once and
   writes the resolved revision / archive SHA-256 into va.toml as pin. *)
let blank_dep name =
  {
    dname = name;
    dpath = None;
    dversion_req = None;
    dgit = None;
    drev = None;
    dbranch = None;
    durl = None;
    dsha256 = None;
    dtarget = None;
  }

let add_entry root name path =
  if
    String.ends_with ~suffix:".git" path
    || List.exists
         (fun prefix -> String.starts_with ~prefix path)
         [ "git@"; "git://"; "ssh://" ]
  then
    let dep = { (blank_dep name) with dgit = Some path } in
    match fetch_git root dep path with
    | Error _ as e -> e
    | Ok () -> (
        match git_resolved_rev (dep_dir root dep) with
        | Some rev ->
            Ok
              (Printf.sprintf "%s = { git = \"%s\", rev = \"%s\" }\n" name path
                 rev)
        | None ->
            errorf
              "error: could not read the current revision of %s to pin it in \
               va.toml. Add the dependency by hand with rev = \"<commit sha>\""
              path)
  else if is_http_registry path then
    let dep = { (blank_dep name) with durl = Some path } in
    match download_archive root dep path with
    | Error _ as e -> e
    | Ok (_, sha) ->
        Ok
          (Printf.sprintf "%s = { url = \"%s\", sha256 = \"%s\" }\n" name path
             sha)
  else Ok (Printf.sprintf "%s = { path = \"%s\" }\n" name path)

let add_dep cwd name path =
  if not (valid_package_name name) then
    errorf "error: invalid package name `%s`" name
  else
    match find_manifest_from cwd with
    | None -> Error "error: no va.toml found (run inside a package)"
    | Some manifest_path -> (
        match parse_manifest manifest_path with
        | Error msg -> Error msg
        | Ok (manifest, _) -> (
            if List.exists (fun d -> d.dname = name) manifest.mdeps then
              errorf "error: dependency `%s` already in va.toml" name
            else
              match read_file manifest_path with
              | Error msg -> Error msg
              | Ok original_text -> (
                  let root = Filename.dirname manifest_path in
                  match add_entry root name path with
                  | Error msg -> Error msg
                  | Ok entry -> (
                      let marker = "[dependencies]" in
                      let text =
                        let n = String.length original_text in
                        let m = String.length marker in
                        match
                          List.find_opt
                            (fun i -> String.sub original_text i m = marker)
                            (List.init (max 0 (n - m + 1)) Fun.id)
                        with
                        | Some i ->
                            String.sub original_text 0 (i + m)
                            ^ "\n" ^ entry
                            ^ String.sub original_text (i + m) (n - i - m)
                        | None -> original_text ^ "\n[dependencies]\n" ^ entry
                      in
                      write_file manifest_path text;
                      match write_lockfile manifest_path with
                      | Ok _ -> Ok ("added " ^ String.trim entry)
                      | Error msg ->
                          write_file manifest_path original_text;
                          Error msg))))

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
            errorf "error: dependency `%s` not in va.toml" name
          else (
            write_file manifest_path (String.concat "\n" kept);
            match write_lockfile manifest_path with
            | Ok _ -> Ok (Printf.sprintf "removed %s" name)
            | Error msg -> Error msg))

let update cwd =
  match find_manifest_from cwd with
  | None -> Error "error: no va.toml found (run inside a package)"
  | Some manifest_path ->
      Result.map
        (fun manifest ->
          Printf.sprintf "locked %d dependencies in va.lock"
            (List.length manifest.mall_deps))
        (write_lockfile manifest_path)
