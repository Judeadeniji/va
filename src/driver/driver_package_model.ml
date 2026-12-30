let current_minor = "0.1.0"
let boundary_minor = "0.2.0"

type source =
  | Path_source of string
  | Registry_source of string * string * string * string
  | Git_source of string * string * string
  | Tarball_source of string * string
  | Stdlib_source of string

let source_identity = function
  | Path_source root -> "path:" ^ root
  | Registry_source (reg, name, version, hash) ->
      String.concat ":" [ "registry"; reg; name; version; hash ]
  | Git_source (repo, rev, sub) -> String.concat ":" [ "git"; repo; rev; sub ]
  | Tarball_source (url, hash) -> "tarball:" ^ url ^ ":" ^ hash
  | Stdlib_source name ->
      "stdlib:" ^ Va_base.Target.compiler_version ^ ":" ^ name

type instance = { iid : int; isource : source }

let dedupe_instances sources =
  let seen = ref [] in
  List.map
    (fun src ->
      let id = source_identity src in
      match List.assoc_opt id !seen with
      | Some iid -> { iid; isource = src }
      | None ->
          let iid = List.length !seen in
          seen := (id, iid) :: !seen;
          { iid; isource = src })
    sources

type kind = Library | Program | Both

type package = {
  proot : string;
  pmanifest_path : string;
  pmanifest : Driver_package.manifest;
  pentry : string option;
  pbin : string option;
  pkind : kind;
  pidentity : string;
  pdiagnostics : string list;
}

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
  let root = canonical root and path = canonical path in
  path = root || String.starts_with ~prefix:(root ^ "/") path

let nearest_manifest file =
  let start =
    let f = canonical file in
    if Sys.file_exists f && Sys.is_directory f then f else Filename.dirname f
  in
  let rec go dir =
    let candidate = Filename.concat dir "va.toml" in
    if Sys.file_exists candidate then Some candidate
    else
      let parent = Filename.dirname dir in
      if parent = dir then None else go parent
  in
  go start

let is_file p = Sys.file_exists p && not (Sys.is_directory p)

let has_main path =
  match Driver_package.read_file path with
  | Error _ -> false
  | Ok text ->
      let file, _ =
        Va_syntax.Parser.parse_file_recover Va_base.Target.default text
      in
      List.exists
        (fun (item : Va_syntax.Ast.item) ->
          match item.idesc with
          | Va_syntax.Ast.Item_fn { fname; _ } -> fname.name = "main"
          | _ -> false)
        file.fitems

let defaults root =
  List.filter is_file
    (List.map (Filename.concat root)
       [ "src/main.va"; "src/lib.va"; "main.va"; "lib.va"; "index.va" ])

let legacy_entry pkg =
  List.find_opt is_file
    (List.map
       (Filename.concat pkg.proot)
       [ "src/lib.va"; "src/main.va"; "index.va" ])

let resolve_root ?target root =
  let root = canonical root in
  let manifest_path = Filename.concat root "va.toml" in
  match Driver_package.parse_manifest ?target manifest_path with
  | Error msg -> Error msg
  | Ok (manifest, errors) -> (
      match errors with
      | _ :: _ -> Error (String.concat "\n" errors)
      | [] ->
          let diagnostics = ref manifest.mwarnings in
          let declared rel label =
            match rel with
            | None -> None
            | Some rel ->
                let path = Filename.concat root rel in
                if not (within ~root path) then (
                  diagnostics :=
                    Printf.sprintf
                      "error[E0202]: `%s = \"%s\"` in %s escapes the package \
                       root. Entry files must live inside the package"
                      label rel manifest_path
                    :: !diagnostics;
                  None)
                else if not (is_file path) then (
                  diagnostics :=
                    Printf.sprintf
                      "error[E0202]: `%s = \"%s\"` in %s names a file that \
                       does not exist. Create it, or point `%s` at the real \
                       entry file"
                      label rel manifest_path label
                    :: !diagnostics;
                  None)
                else Some (canonical path)
          in
          let entry_declared =
            match manifest.mentry with
            | Some _ as e -> e
            | None -> manifest.mlegacy_package_entry
          in
          let entry = declared entry_declared "entry" in
          let bin_declared = declared manifest.mbin "bin" in
          let entry, bin =
            match (entry, bin_declared) with
            | Some _, _ -> (entry, bin_declared)
            | None, Some b -> (Some b, Some b)
            | None, None -> (
                match defaults root with
                | [] -> (None, None)
                | [ only ] -> (Some (canonical only), None)
                | first :: second :: _ ->
                    diagnostics :=
                      Printf.sprintf
                        "warning[W0202]: package at %s has more than one \
                         possible entry (%s and %s) and no `entry` in va.toml, \
                         so own commands and imports may pick different files. \
                         Set `entry = \"...\"` (and `bin = \"...\"` for the \
                         program) to pick one. This becomes an error in VA %s"
                        root first second boundary_minor
                      :: !diagnostics;
                    (Some (canonical first), None))
          in
          let bin =
            match bin with
            | Some _ as b -> b
            | None -> (
                match entry with Some e when has_main e -> Some e | _ -> None)
          in
          let kind =
            match (entry, bin) with
            | Some e, Some b when e <> b -> Both
            | _, Some _ -> Program
            | _ -> Library
          in
          let hard =
            List.filter (String.starts_with ~prefix:"error") !diagnostics
          in
          if hard <> [] then Error (String.concat "\n" (List.rev hard))
          else
            Ok
              {
                proot = root;
                pmanifest_path = manifest_path;
                pmanifest = manifest;
                pentry = entry;
                pbin = bin;
                pkind = kind;
                pidentity = source_identity (Path_source root);
                pdiagnostics = List.rev !diagnostics;
              })

let resolve_for_file ?target file =
  match nearest_manifest file with
  | None -> Ok None
  | Some manifest ->
      Result.map Option.some (resolve_root ?target (Filename.dirname manifest))

let normalize_relative path =
  let parts =
    List.fold_left
      (fun acc part ->
        match part with
        | "" | "." -> acc
        | ".." -> (
            match acc with ".." :: _ | [] -> ".." :: acc | _ :: rest -> rest)
        | part -> part :: acc)
      []
      (String.split_on_char '/' path)
  in
  match List.rev parts with [] -> "." | parts -> String.concat "/" parts

type lock_edge = { lalias : string; lsource : string }

let lock_edge_text e =
  Printf.sprintf "alias=%s source=path:%s" e.lalias
    (normalize_relative e.lsource)

let parse_lock_edge line =
  match String.split_on_char ' ' (String.trim line) with
  | [ a; s ]
    when String.starts_with ~prefix:"alias=" a
         && String.starts_with ~prefix:"source=path:" s ->
      Some
        {
          lalias = String.sub a 6 (String.length a - 6);
          lsource = String.sub s 12 (String.length s - 12);
        }
  | _ -> None

let fix_manifest_text text =
  let lines = String.split_on_char '\n' text in
  let section = ref "" in
  let moved = ref None in
  let kept =
    List.filter
      (fun raw ->
        let line = String.trim raw in
        if String.starts_with ~prefix:"[" line then (
          section := line;
          true)
        else if
          !section = "[package]"
          && String.starts_with ~prefix:"entry" line
          && String.contains line '='
        then (
          moved := Some line;
          false)
        else true)
      lines
  in
  match !moved with
  | None -> text
  | Some entry_line ->
      (* Insert at end of root table: before first section header. *)
      let rec insert acc = function
        | [] -> List.rev (entry_line :: acc)
        | raw :: rest as all ->
            if String.starts_with ~prefix:"[" (String.trim raw) then
              List.rev acc @ (entry_line :: all)
            else insert (raw :: acc) rest
      in
      String.concat "\n" (insert [] kept)
