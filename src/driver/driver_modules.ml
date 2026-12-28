open Va_base

(* User module resolution and manifest checks (D-MOD). *)

let decode_import_literal text =
  let n = String.length text in
  if n >= 2 && text.[0] = '"' && text.[n - 1] = '"' then
    Some (String.sub text 1 (n - 2))
  else None

let imports_of_source target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  List.filter_map
    (fun (item : Va_syntax.Ast.item) ->
      match item.idesc with
      | Va_syntax.Ast.Item_binding
          {
            binit =
              Some
                {
                  Va_syntax.Ast.edesc =
                    Va_syntax.Ast.Expr_intrinsic
                      ( { Va_syntax.Ast.name = "import"; _ },
                        [
                          {
                            Va_syntax.Ast.edesc = Va_syntax.Ast.Expr_literal lit;
                            _;
                          };
                        ] );
                  _;
                };
            _;
          } ->
          decode_import_literal lit.ltext
      | _ -> None)
    file.fitems

let resolve_import_path ~from_file literal =
  let dir = Filename.dirname from_file in
  let candidates =
    [
      Filename.concat dir literal;
      Filename.concat dir (literal ^ ".va");
      Filename.concat (Filename.concat dir literal) "index.va";
    ]
  in
  List.find_opt
    (fun p -> Sys.file_exists p && not (Sys.is_directory p))
    candidates

let stdlib_names =
  [
    "builtin";
    "mem";
    "heap";
    "collections";
    "string";
    "fmt";
    "io";
    "fs";
    "math";
    "os";
    "time";
    "thread";
    "sync";
    "backdrop";
    "testing";
    "debug";
    "sys";
  ]

(* va.toml manifest (D-MOD-5): [dependencies] name = { path = "..." } or
   name = "..." path strings; [native] libs = ["m", ...]. Minimal TOML
   subset parser, deterministic, offline. *)
let find_manifest from_file =
  let rec go dir depth =
    if depth > 8 then None
    else
      let candidate = Filename.concat dir "va.toml" in
      if Sys.file_exists candidate then Some candidate
      else
        let parent = Filename.dirname dir in
        if parent = dir then None else go parent (depth + 1)
  in
  go (Filename.dirname from_file) 0

let manifest_deps manifest_path =
  match
    try Ok (In_channel.with_open_bin manifest_path In_channel.input_all)
    with Sys_error msg -> Error msg
  with
  | Error _ -> []
  | Ok text ->
      let section = ref "" in
      List.filter_map
        (fun line ->
          let line = String.trim line in
          if String.starts_with ~prefix:"[" line then (
            section := line;
            None)
          else if !section = "[dependencies]" then
            match String.split_on_char '=' line with
            | name :: rest -> (
                let name = String.trim name in
                let value = String.concat "=" rest in
                let extract key =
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
                  match go parts with
                  | Some _ as v -> v
                  | None -> (
                      match parts with
                      | _ :: v :: _ when not (String.contains value '{') ->
                          Some v
                      | _ -> None)
                in
                match extract "path" with
                | Some path -> Some (name, path)
                | None ->
                    if extract "git" <> None || extract "url" <> None then
                      Some (name, Filename.concat ".va-deps" name)
                    else None)
            | [] -> None
          else None)
        (String.split_on_char '\n' text)

let resolve_manifest_import ~from_file literal =
  match find_manifest from_file with
  | None -> None
  | Some manifest -> (
      let root = Filename.dirname manifest in
      let head =
        match String.split_on_char '/' literal with
        | h :: _ -> h
        | [] -> literal
      in
      match List.assoc_opt head (manifest_deps manifest) with
      | Some dep_path ->
          let rest =
            if literal = head then ""
            else
              String.sub literal
                (String.length head + 1)
                (String.length literal - String.length head - 1)
          in
          let base = Filename.concat root dep_path in
          let candidates =
            [
              Filename.concat base rest;
              Filename.concat base (rest ^ ".va");
              Filename.concat (Filename.concat base rest) "index.va";
              Filename.concat base "src/lib.va";
              Filename.concat base "src/main.va";
              Filename.concat base "index.va";
            ]
          in
          List.find_opt
            (fun p -> Sys.file_exists p && not (Sys.is_directory p))
            candidates
      | None -> None)

(* Manifest validation + native libs for the package containing [file]. *)
let manifest_check file =
  match find_manifest file with
  | None -> Ok []
  | Some manifest_path -> (
      match Driver_package.parse_manifest manifest_path with
      | Error msg -> Error msg
      | Ok (manifest, parse_errors) -> (
          match
            Driver_package.validate
              (Filename.dirname manifest_path)
              manifest parse_errors
          with
          | [] -> (
              match Driver_package.verify_lockfile manifest_path with
              | Ok () -> Ok manifest.Driver_package.mnative_libs
              | Error msg -> Error msg)
          | errors -> Error (String.concat "\n" errors)))
