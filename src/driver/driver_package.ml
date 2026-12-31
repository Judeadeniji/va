(* Package manifest: va.toml schema checks over Driver_toml (the
   tomli port), and SemVer checks. Registry resolution, fetching,
   hashes, and va.lock: Driver_package_ops. *)

type dep = {
  dname : string;
  dpath : string option;
  dversion_req : string option;
  dgit : string option;
  drev : string option; (* pinned rev or tag; a branch alone is not a pin *)
  dbranch : string option;
  durl : string option;
  dsha256 : string option;
  dtarget : string option;
      (* cfg(...) predicate or target triple this dep is conditional on *)
}

type manifest = {
  mname : string option;
  mversion : string option;
  medition : string option;
  mdeps : dep list;
  (* dependencies for the active target *)
  mall_deps : dep list;
  (* every target's dependencies: the lockfile pins all of them *)
  mnative_libs : string list;
  mdefault_target : string option;
  (* [targets] default = "<arch>-<os>-<abi>" full triple *)
  msupported_targets : string list;
      (* [targets] supported = [...]; checked by the matrix (M3) *)
  mcheck_targets : string option;
      (* [targets] check = "all" | "host" | "none" *)
  mentry : string option;
  mbin : string option;
  mlegacy_package_entry : string option;
  maliases : (string * string) list;
  (* [alias] import shorthand: name -> long import target. An alias
     is only a shorter spelling; the target keeps its identity. *)
  mlint : (string * Va_base.Lint_family.level) list;
  mfiles_include : string list;
  mfiles_exclude : string list;
  (* [lint] section entries in written order: family name (or the
     [lint] group) to level. Order matters, see Driver_lint_config. *)
  mwarnings : string list;
}

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let write_file path text =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)

let between c lo hi = c >= lo && c <= hi
let words text = String.split_on_char ' ' text

let eval_cfg (target : Va_base.Target.t) text =
  let os = Va_base.Target.os_to_string target.os in
  let arch = Va_base.Target.arch_to_string target.arch in
  let is_unix = Va_base.Target.is_unix target.os in
  let unknown what =
    Error
      (Printf.sprintf
         "error[E0202]: unsupported target predicate `%s` in va.toml. \
          Supported predicates look like cfg(os = \"linux\"), cfg(arch = \
          \"x86_64\"), cfg(unix), and all(...)/any(...)/not(...) combinations \
          of those"
         what)
  in
  (* Tokens: identifiers, quoted values (quotes kept), and punctuation. *)
  let tokens =
    let n = String.length text in
    let ident_char c =
      between c 'a' 'z' || between c 'A' 'Z' || between c '0' '9' || c = '_'
    in
    let rec scan i acc =
      if i >= n then List.rev acc
      else
        match text.[i] with
        | ' ' | '\t' -> scan (i + 1) acc
        | '(' | ')' | ',' | '=' -> scan (i + 1) (String.make 1 text.[i] :: acc)
        | ('"' | '\'') as quote -> (
            match String.index_from_opt text (i + 1) quote with
            | Some j -> scan (j + 1) (String.sub text i (j - i + 1) :: acc)
            | None -> List.rev ("?" :: acc))
        | c when ident_char c ->
            let j = ref i in
            while !j < n && ident_char text.[!j] do
              incr j
            done;
            scan !j (String.sub text i (!j - i) :: acc)
        | _ -> scan (i + 1) ("?" :: acc)
    in
    scan 0 []
  in
  let unquote tok =
    let len = String.length tok in
    if len >= 2 && (tok.[0] = '"' || tok.[0] = '\'') then
      Some (String.sub tok 1 (len - 2))
    else None
  in
  let compare name value =
    let known values actual =
      if List.mem value values then Ok (value = actual)
      else unknown (name ^ " = \"" ^ value ^ "\"")
    in
    match name with
    | "os" | "target_os" ->
        known (words "linux macos windows freebsd wasi freestanding") os
    | "abi" | "target_abi" ->
        known
          (words "gnu musl msvc none")
          (Va_base.Target.abi_to_string target.abi)
    | "optimize" ->
        known
          (words "debug release_safe release_fast release_small")
          (Va_base.Target.optimize_to_string target.optimize)
    | "arch" | "target_arch" ->
        known (words "x86_64 aarch64 riscv64 x86 arm wasm32") arch
    | "family" | "target_family" ->
        known [ "unix"; "windows" ] (if is_unix then "unix" else "windows")
    | "endian" | "target_endian" ->
        known [ "little"; "big" ]
          (match target.endian with Little -> "little" | Big -> "big")
    | "pointer_width" | "target_pointer_width" ->
        known [ "32"; "64" ] (string_of_int target.ptr_bits)
    | _ -> unknown name
  in
  let rec parse = function
    | (("all" | "any" | "not") as combinator) :: "(" :: rest -> (
        match parse_list rest with
        | Error _ as e -> e
        | Ok (values, rest) -> (
            match combinator with
            | "all" -> Ok (List.for_all Fun.id values, rest)
            | "any" -> Ok (List.exists Fun.id values, rest)
            | _ -> (
                match values with
                | [ value ] -> Ok (not value, rest)
                | _ -> unknown "not(...) with other than one predicate")))
    | name :: "=" :: value :: rest -> (
        match unquote value with
        | Some value -> (
            match compare name value with
            | Ok result -> Ok (result, rest)
            | Error _ as e -> e)
        | None -> unknown name)
    | "unix" :: rest -> Ok (is_unix, rest)
    | "windows" :: rest -> Ok (target.os = Va_base.Target.Windows, rest)
    | tok :: _ -> unknown tok
    | [] -> unknown (String.trim text)
  and parse_list toks =
    match toks with
    | ")" :: rest -> Ok ([], rest)
    | "," :: rest -> parse_list rest
    | _ -> (
        match parse toks with
        | Error _ as e -> e
        | Ok (value, rest) -> (
            match parse_list rest with
            | Ok (values, rest) -> Ok (value :: values, rest)
            | Error _ as e -> e))
  in
  match parse tokens with
  | Ok (value, []) -> Ok value
  | Ok _ -> unknown (String.trim text)
  | Error _ as e -> e

(* [Deps false]: target section not matching this target; entries are
   still parsed and checked, just not used for this build. *)
let is_hex text =
  text <> ""
  && String.for_all
       (fun c -> between c '0' '9' || between c 'a' 'f' || between c 'A' 'F')
       text

(* Git deps must pin a rev/tag and tarball deps their SHA-256, so a
   build never silently picks up different code than described. *)
let dep_pin_errors dep =
  let git_errors =
    match dep.dgit with
    | Some _ when dep.drev = None ->
        [
          (match dep.dbranch with
          | Some branch ->
              Printf.sprintf
                "error[E0202]: git dependency `%s` pins only branch `%s`, and \
                 branches move, so builds would not be reproducible. Pin an \
                 exact revision instead, for example rev = \"<commit sha>\" or \
                 tag = \"<release tag>\""
                dep.dname branch
          | None ->
              Printf.sprintf
                "error[E0202]: git dependency `%s` has no pinned revision, so \
                 builds would not be reproducible. Add rev = \"<commit sha>\" \
                 or tag = \"<release tag>\" to its entry in va.toml"
                dep.dname);
        ]
    | _ -> []
  in
  let url_errors =
    match (dep.durl, dep.dsha256) with
    | Some _, None ->
        [
          Printf.sprintf
            "error[E0202]: tarball dependency `%s` has no sha256 in va.toml, \
             so the download cannot be verified. Download the archive, run \
             `sha256sum` on it, and add sha256 = \"<hash>\" to its entry"
            dep.dname;
        ]
    | Some _, Some hash when not (String.length hash = 64 && is_hex hash) ->
        [
          Printf.sprintf
            "error[E0202]: sha256 for tarball dependency `%s` is not a SHA-256 \
             hash (64 hexadecimal characters). Run `sha256sum` on the archive \
             and copy the hash into va.toml"
            dep.dname;
        ]
    | _ -> []
  in
  git_errors @ url_errors

let stdlib_names_for_manifest = Driver_manifest_schema.stdlib_names

(* The manifest resolver proper. va.toml is parsed as TOML by
   Driver_toml (the tomli port); this walk checks the parsed table
   against the manifest schema. Unknown root keys warn, unknown
   sections and wrong types error, and every diagnostic names the
   fix. Dependencies are for third-party and local packages only:
   standard library packages resolve by name with no declaration. *)
let parse_manifest_text ?(target = Va_base.Target.default) text =
  let empty_manifest warnings =
    {
      mname = None;
      mversion = None;
      medition = None;
      mdeps = [];
      mall_deps = [];
      mnative_libs = [];
      mdefault_target = None;
      msupported_targets = [];
      mcheck_targets = None;
      mentry = None;
      mbin = None;
      mlegacy_package_entry = None;
      maliases = [];
      mlint = [];
      mfiles_include = [];
      mfiles_exclude = [];
      mwarnings = warnings;
    }
  in
  (* A UTF-8 byte order mark is common in editor-written files; TOML
     itself does not allow one, so strip it before parsing. *)
  let text =
    if String.starts_with ~prefix:"\xef\xbb\xbf" text then
      String.sub text 3 (String.length text - 3)
    else text
  in
  match Driver_toml.loads text with
  | Error e ->
      ( empty_manifest [],
        [
          Printf.sprintf "error[E0202]: invalid va.toml: %s"
            (Driver_toml.format_error e);
        ] )
  | Ok root ->
      let errors = ref [] and warnings = ref [] in
      let error fmt =
        Printf.ksprintf (fun msg -> errors := msg :: !errors) fmt
      in
      let name = ref None and version = ref None and edition = ref None in
      let entry = ref None and bin = ref None and legacy_entry = ref None in
      let deps = ref [] and all_deps = ref [] and aliases = ref [] in
      let native_libs = ref [] in
      let default_target = ref None and supported_targets = ref [] in
      let check_targets = ref None in
      let lint_entries = ref [] in
      let files_include = ref [] in
      let files_exclude = ref [] in
      let edit_distance a b =
        let la = String.length a and lb = String.length b in
        let prev = Array.init (lb + 1) (fun j -> j) in
        for i = 1 to la do
          let cur = Array.make (lb + 1) i in
          for j = 1 to lb do
            let cost = if a.[i - 1] = b.[j - 1] then 0 else 1 in
            cur.(j) <-
              min (min (prev.(j) + 1) (cur.(j - 1) + 1)) (prev.(j - 1) + cost)
          done;
          Array.blit cur 0 prev 0 (lb + 1)
        done;
        prev.(lb)
      in
      let suggest key known =
        match
          List.sort compare (List.map (fun k -> (edit_distance key k, k)) known)
        with
        | (d, k) :: _ when d <= 2 -> Printf.sprintf "; did you mean `%s`?" k
        | _ -> ""
      in
      let as_string what = function
        | Driver_toml.String v -> Some v
        | value ->
            error
              "error[E0202]: %s in va.toml must be a quoted string, not a \
               value of type %s"
              what
              (Driver_toml.type_name value);
            None
      in
      let set_string r key value =
        match as_string (Printf.sprintf "`%s`" key) value with
        | Some "" -> error "error[E0202]: `%s` in va.toml must not be empty" key
        | Some v -> r := Some v
        | None -> ()
      in
      (* entry/bin stay inside the package: a relative path whose
         normalized form never climbs above the package root. *)
      let set_path r label value =
        match as_string (Printf.sprintf "`%s`" label) value with
        | None -> ()
        | Some v ->
            let escapes =
              let rec go depth = function
                | [] -> false
                | ("" | ".") :: rest -> go depth rest
                | ".." :: rest -> depth = 0 || go (depth - 1) rest
                | _ :: rest -> go (depth + 1) rest
              in
              go 0 (String.split_on_char '/' v)
            in
            if v = "" || (not (Filename.is_relative v)) || escapes then
              error
                "error[E0202]: `%s` in va.toml must be a quoted relative path \
                 inside the package, for example %s = \"lib.va\""
                label label
            else r := Some v
      in
      let parse_dep key value =
        let is_version_text v =
          v <> ""
          && (between v.[0] '0' '9'
             || List.mem v.[0] [ '^'; '~'; '>'; '<'; '=' ])
        in
        let fields =
          match value with
          | Driver_toml.String bare ->
              if is_version_text bare then [ ("version", bare) ]
              else [ ("path", bare) ]
          | Driver_toml.Table table ->
              let known =
                List.map
                  (fun k -> k.Driver_manifest_schema.kname)
                  Driver_manifest_schema.dependency_keys
              in
              List.filter_map
                (fun (k, v) ->
                  if not (List.mem k known) then (
                    error
                      "error[E0202]: dependency `%s` has unknown key `%s` in \
                       va.toml. Known keys: %s"
                      key k (String.concat ", " known);
                    None)
                  else
                    match
                      as_string
                        (Printf.sprintf "dependency `%s` key `%s`" key k)
                        v
                    with
                    | Some v -> Some (k, v)
                    | None -> None)
                table.entries
          | value ->
              error
                "error[E0202]: dependency `%s` in va.toml must be a quoted \
                 version or path, or a table like { path = \"../%s\" }, not a \
                 %s"
                key key
                (Driver_toml.type_name value);
              []
        in
        let field k = List.assoc_opt k fields in
        let rev = field "rev" and tag = field "tag" in
        (match (rev, tag) with
        | Some _, Some _ ->
            error
              "error[E0202]: dependency `%s` sets both rev and tag in va.toml. \
               Keep only the one that should be checked out"
              key
        | _ -> ());
        let dep =
          {
            dname = key;
            dpath = field "path";
            dversion_req = field "version";
            dgit = field "git";
            drev = (match rev with Some _ as r -> r | None -> tag);
            dbranch = field "branch";
            durl = field "url";
            dsha256 = field "sha256";
            dtarget = None;
          }
        in
        let sources =
          List.filter_map
            (fun (label, present) -> if present then Some label else None)
            [
              ("path", dep.dpath <> None);
              ("git", dep.dgit <> None);
              ("url", dep.durl <> None);
            ]
        in
        (match sources with
        | _ :: _ :: _ ->
            error
              "error[E0202]: dependency `%s` sets %s in va.toml, so it is not \
               clear where it comes from. Keep only one source"
              key
              (String.concat " and " sources)
        | [] when dep.dversion_req = None ->
            error
              "error[E0202]: dependency `%s` in va.toml does not say where it \
               comes from. Give it a path, a version, a git URL with a pinned \
               rev or tag, or a tarball url with a sha256"
              key
        | _ -> ());
        dep
      in
      let add_deps ~included ~predicate table =
        List.iter
          (fun (key, value) ->
            if List.mem key stdlib_names_for_manifest then
              error
                "error[E0202]: dependency `%s` in va.toml names a standard \
                 library package. Standard library packages need no \
                 declaration: remove this entry and import it directly with \
                 @import(\"%s\"). Dependencies are for third-party and local \
                 packages; to depend on a different package, give it an alias \
                 that is not a standard library name"
                key key;
            let dep = { (parse_dep key value) with dtarget = predicate } in
            all_deps := dep :: !all_deps;
            if included then
              if List.exists (fun d -> d.dname = key) !deps then
                error
                  "error[E0202]: duplicate dependency alias `%s` in va.toml \
                   for this target. Rename one of them, or make their target \
                   predicates disjoint"
                  key
              else deps := dep :: !deps
            else errors := dep_pin_errors dep @ !errors)
          table.Driver_toml.entries
      in
      let unsupported_section header =
        error
          "error[E0202]: unsupported section %s in va.toml, so nothing in it \
           would take effect. Supported sections are [package], \
           [dependencies], [alias], [link], [lint], [targets], and \
           target-specific dependencies like [target.'cfg(os = \
           \"linux\")'.dependencies]"
          header
      in
      let as_table header = function
        | Driver_toml.Table table -> Some table
        | value ->
            error
              "error[E0202]: %s in va.toml must be a table, not a %s. Write it \
               as a [%s] section"
              header
              (Driver_toml.type_name value)
              header;
            None
      in
      let string_array what = function
        | Driver_toml.Array values ->
            List.filter_map
              (fun value ->
                match value with
                | Driver_toml.String v -> Some v
                | value ->
                    error
                      "error[E0202]: %s in va.toml must be an array of quoted \
                       strings, not %s values"
                      what
                      (Driver_toml.type_name value);
                    None)
              values
        | value ->
            error
              "error[E0202]: %s in va.toml must be an array of quoted strings, \
               for example %s = [\"m\"], not a %s"
              what what
              (Driver_toml.type_name value);
            []
      in
      let handle_targets table =
        List.iter
          (fun (key, value) ->
            match key with
            | "default" -> (
                match as_string "`default`" value with
                | None -> ()
                | Some v -> (
                    match String.split_on_char '-' v with
                    | [ _; _; _ ] -> (
                        match Va_base.Target.parse v with
                        | Some t when Va_base.Target.valid_abi t.os t.abi ->
                            default_target := Some v
                        | Some _ ->
                            error
                              "error[E0202]: [targets] default `%s` in va.toml \
                               names an ABI that does not exist for that OS. \
                               Linux takes gnu, musl, or none; Windows takes \
                               msvc or none; other systems take none"
                              v
                        | None ->
                            error
                              "error[E0202]: [targets] default `%s` in va.toml \
                               is not a target triple. Write a full triple, \
                               for example default = \"x86_64-linux-gnu\""
                              v)
                    | _ ->
                        error
                          "error[E0202]: [targets] default `%s` in va.toml \
                           must be a full triple including the ABI, for \
                           example default = \"x86_64-linux-gnu\" or \
                           \"x86_64-linux-none\""
                          v))
            | "supported" ->
                supported_targets := string_array "`supported`" value;
                List.iter
                  (fun v ->
                    match Va_base.Target.parse v with
                    | Some t
                      when List.length (String.split_on_char '-' v) = 3
                           && Va_base.Target.valid_abi t.os t.abi ->
                        ()
                    | _ ->
                        error
                          "error[E0202]: [targets] supported entry `%s` in \
                           va.toml is not a valid full target triple including \
                           the ABI, for example \"x86_64-linux-gnu\" or \
                           \"x86_64-linux-none\""
                          v)
                  !supported_targets
            | "check" -> (
                match as_string "`check`" value with
                | Some (("all" | "host" | "none") as v) ->
                    check_targets := Some v
                | Some _ ->
                    error
                      "error[E0202]: [targets] check in va.toml must be \
                       \"all\", \"host\", or \"none\", for example check = \
                       \"all\""
                | None -> ())
            | _ ->
                error
                  "error[E0202]: unknown key `%s` in [targets] in va.toml. \
                   Supported keys are default, supported, and check, for \
                   example default = \"x86_64-linux-gnu\""
                  key)
          table.Driver_toml.entries
      in
      let handle_target_table table =
        List.iter
          (fun (key, value) ->
            let included_and_predicate =
              if
                String.starts_with ~prefix:"cfg(" key
                && String.ends_with ~suffix:")" key
              then (
                match
                  eval_cfg target (String.sub key 4 (String.length key - 5))
                with
                | Ok matches -> Some (matches, Some key)
                | Error msg ->
                    errors := msg :: !errors;
                    None)
              else
                (* Cargo-style triple: [target.x86_64-linux.dependencies]. *)
                match Va_base.Target.parse key with
                | Some wanted ->
                    let abi_matches =
                      match String.split_on_char '-' key with
                      | [ _; _; _ ] -> wanted.abi = target.Va_base.Target.abi
                      | _ -> true
                    in
                    Some
                      ( wanted.os = target.Va_base.Target.os
                        && wanted.arch = target.Va_base.Target.arch
                        && abi_matches,
                        Some key )
                | None ->
                    unsupported_section (Printf.sprintf "[target.%s]" key);
                    None
            in
            match (included_and_predicate, as_table "target" value) with
            | Some (included, predicate), Some sub ->
                List.iter
                  (fun (sub_key, sub_value) ->
                    if sub_key = "dependencies" then
                      match as_table "dependencies" sub_value with
                      | Some deps_table ->
                          add_deps ~included ~predicate deps_table
                      | None -> ()
                    else
                      unsupported_section
                        (Printf.sprintf "[target.%s.%s]" key sub_key))
                  sub.entries
            | _ -> ())
          table.Driver_toml.entries
      in
      let handle_lint table =
        List.iter
          (fun (key, value) ->
            if not (Va_base.Lint_family.is_known_name key) then
              error
                "error[E0202]: unknown lint family `%s` in [lint] in \
                 va.toml%s. Known families: %s"
                key
                (suggest key Va_base.Lint_family.names)
                (String.concat ", " Va_base.Lint_family.names)
            else
              match as_string (Printf.sprintf "[lint] `%s`" key) value with
              | None -> ()
              | Some text -> (
                  match Va_base.Lint_family.level_of_string text with
                  | Some level -> lint_entries := (key, level) :: !lint_entries
                  | None ->
                      error
                        "error[E0202]: [lint] `%s` in va.toml must be \
                         \"allow\", \"warn\", \"deny\", or \"forbid\", for \
                         example %s = \"warn\""
                        key key))
          table.Driver_toml.entries
      in
      let handle_package table =
        List.iter
          (fun (key, value) ->
            match key with
            | "name" -> set_string name key value
            | "version" -> set_string version key value
            | "edition" -> set_string edition key value
            | "entry" ->
                (match as_string "`entry`" value with
                | Some v -> legacy_entry := Some v
                | None -> legacy_entry := Some "");
                warnings :=
                  "warning[W0202]: `entry` under [package] in va.toml is \
                   deprecated; entry belongs in the root table. Run `va check \
                   --fix va.toml` to move it. This becomes an error in VA \
                   0.2.0" :: !warnings
            | _ when String.starts_with ~prefix:"x-" key -> ()
            | _ ->
                warnings :=
                  Printf.sprintf
                    "warning[W0202]: unknown key `%s` in va.toml%s. It is \
                     ignored; extension keys start with `x-`"
                    key
                    (suggest key (words "name version edition entry bin"))
                  :: !warnings)
          table.Driver_toml.entries
      in
      List.iter
        (fun (key, value) ->
          match (key, value) with
          | "name", _ -> set_string name key value
          | "version", _ -> set_string version key value
          | "edition", _ -> set_string edition key value
          | "entry", _ -> set_path entry "entry" value
          | "bin", _ -> set_path bin "bin" value
          | "package", _ -> (
              match as_table "package" value with
              | Some table -> handle_package table
              | None -> ())
          | "dependencies", _ -> (
              match as_table "dependencies" value with
              | Some table -> add_deps ~included:true ~predicate:None table
              | None -> ())
          | "alias", _ -> (
              match as_table "alias" value with
              | Some table ->
                  List.iter
                    (fun (alias, target_value) ->
                      match
                        as_string
                          (Printf.sprintf "alias `%s`" alias)
                          target_value
                      with
                      | Some target when target <> "" ->
                          if List.mem alias stdlib_names_for_manifest then
                            error
                              "error[E0202]: alias `%s` in va.toml names a \
                               standard library package, so @import(\"%s\") \
                               would mean two things. Rename the alias"
                              alias alias
                          else aliases := (alias, target) :: !aliases
                      | _ ->
                          error
                            "error[E0202]: alias `%s` in va.toml [alias] must \
                             be a quoted import target, for example %s = \
                             \"src/shared/utils\" or %s = \"mem\""
                            alias alias alias)
                    table.entries
              | None -> ())
          | (("link" | "native") as section), _ -> (
              if section = "native" then
                error
                  "error[E0202]: [native] in va.toml is the old name for the \
                   linking section. Rename the section to [link]";
              match as_table section value with
              | Some table ->
                  List.iter
                    (fun (k, v) ->
                      if k = "libs" then native_libs := string_array "`libs`" v
                      else
                        error
                          "error[E0202]: unknown key `%s` in [%s] in va.toml. \
                           The only supported key is libs, for example libs = \
                           [\"m\"]"
                          k section)
                    table.entries
              | None -> ())
          | "files", _ -> (
              match as_table "files" value with
              | Some table ->
                  List.iter
                    (fun (k, v) ->
                      match k with
                      | "include" -> files_include := string_array "`include`" v
                      | "exclude" -> files_exclude := string_array "`exclude`" v
                      | _ ->
                          error
                            "error[E0202]: unknown key `%s` in [files] in \
                             va.toml. Supported keys are include and exclude, \
                             for example exclude = [\"fixtures/**\"]"
                            k)
                    table.entries
              | None -> ())
          | "lint", _ -> (
              match as_table "lint" value with
              | Some table -> handle_lint table
              | None -> ())
          | "targets", _ -> (
              match as_table "targets" value with
              | Some table -> handle_targets table
              | None -> ())
          | "target", _ -> (
              match as_table "target" value with
              | Some table -> handle_target_table table
              | None -> ())
          | _ when String.starts_with ~prefix:"x-" key -> ()
          | _, Driver_toml.Table _ ->
              unsupported_section (Printf.sprintf "[%s]" key)
          | _, Driver_toml.Array (Driver_toml.Table _ :: _) ->
              unsupported_section (Printf.sprintf "[[%s]]" key)
          | _ ->
              warnings :=
                Printf.sprintf
                  "warning[W0202]: unknown key `%s` in va.toml%s. It is \
                   ignored; extension keys start with `x-`"
                  key
                  (suggest key (words "name version edition entry bin"))
                :: !warnings)
        root.entries;
      ( {
          mname = !name;
          mversion = !version;
          medition = !edition;
          mdeps = List.rev !deps;
          mall_deps = List.rev !all_deps;
          mnative_libs = !native_libs;
          mdefault_target = !default_target;
          msupported_targets = !supported_targets;
          mcheck_targets = !check_targets;
          mentry = !entry;
          mbin = !bin;
          mlegacy_package_entry = !legacy_entry;
          maliases = List.rev !aliases;
          mlint = List.rev !lint_entries;
          mfiles_include = !files_include;
          mfiles_exclude = !files_exclude;
          mwarnings = List.rev !warnings;
        },
        List.rev !errors )

let parse_manifest ?target path =
  match read_file path with
  | Error msg -> Error msg
  | Ok text -> Ok (parse_manifest_text ?target text)

(* SemVer 2.0.0: (major, minor, patch, prerelease, components written);
   the last field sets caret/tilde bounds (^0 is <1.0.0, ^0.0.3 exact). *)
let parse_semver text =
  let core_pre =
    match String.split_on_char '+' (String.trim text) with
    | core :: _ -> core
    | [] -> ""
  in
  let core, pre =
    match String.index_opt core_pre '-' with
    | Some i ->
        ( String.sub core_pre 0 i,
          Some (String.sub core_pre (i + 1) (String.length core_pre - i - 1)) )
    | None -> (core_pre, None)
  in
  let numeric part =
    part <> ""
    && String.for_all (fun c -> c >= '0' && c <= '9') part
    &&
      try
        ignore (int_of_string part);
        true
      with Failure _ -> false
  in
  let pre_ok =
    match pre with
    | None -> true
    | Some pre ->
        List.for_all
          (fun part ->
            part <> ""
            && String.for_all
                 (fun c ->
                   (c >= '0' && c <= '9')
                   || (c >= 'a' && c <= 'z')
                   || (c >= 'A' && c <= 'Z')
                   || c = '-')
                 part)
          (String.split_on_char '.' pre)
  in
  let parts = String.split_on_char '.' core in
  if (not pre_ok) || not (List.for_all numeric parts) then None
  else
    match List.map int_of_string parts with
    | [ a; b; c ] -> Some (a, b, c, pre, 3)
    | [ a; b ] -> Some (a, b, 0, pre, 2)
    | [ a ] -> Some (a, 0, 0, pre, 1)
    | _ -> None

let compare_semver (a, b, c, pre_a, _) (d, e, f, pre_b, _) =
  let cmp = compare (a, b, c) (d, e, f) in
  if cmp <> 0 then cmp
  else
    match (pre_a, pre_b) with
    | None, None -> 0
    | None, Some _ -> 1
    | Some _, None -> -1
    | Some x, Some y ->
        let numeric part =
          part <> "" && String.for_all (fun c -> c >= '0' && c <= '9') part
        in
        let rec go xs ys =
          match (xs, ys) with
          | [], [] -> 0
          | [], _ -> -1
          | _, [] -> 1
          | x :: xs, y :: ys ->
              let cmp =
                if numeric x && numeric y then
                  compare (int_of_string x) (int_of_string y)
                else if numeric x then -1
                else if numeric y then 1
                else compare x y
              in
              if cmp <> 0 then cmp else go xs ys
        in
        go (String.split_on_char '.' x) (String.split_on_char '.' y)

let compare_versions a b =
  match (parse_semver a, parse_semver b) with
  | Some x, Some y -> compare_semver x y
  | Some _, None -> 1
  | None, Some _ -> -1
  | None, None -> compare a b

let split_req req =
  let req = String.trim req in
  let strip prefix =
    String.sub req (String.length prefix)
      (String.length req - String.length prefix)
  in
  List.find_map
    (fun prefix ->
      if String.starts_with ~prefix req then Some (prefix, strip prefix)
      else None)
    [ ">="; "<="; "^"; "~"; "="; ">"; "<" ]
  |> Option.value ~default:("^", req)

(* Requirements: "1.2.3"/"^1.2" caret, "~1.2.3", ">=1.2.3", "=1.2.3".
   Caret pre-1.0: ^0.2.3 allows <0.3.0, ^0.0.3 only 0.0.3. Pre-releases
   satisfy only a requirement naming a pre-release of that version. *)
let version_satisfies req version =
  let op, rest = split_req req in
  match (parse_semver rest, parse_semver version) with
  | Some ((ra, rb, rc, rpre, parts) as r), Some ((a, b, c, pre, _) as v) -> (
      let prerelease_allowed =
        pre = None || (rpre <> None && (ra, rb, rc) = (a, b, c))
      in
      if not prerelease_allowed then false
      else
        let cmp = compare_semver v r in
        let same_major = a = ra in
        let same_minor = same_major && b = rb in
        match op with
        | "=" -> cmp = 0
        | ">=" -> cmp >= 0
        | "<=" -> cmp <= 0
        | ">" -> cmp > 0
        | "<" -> cmp < 0
        | "~" -> cmp >= 0 && if parts = 1 then same_major else same_minor
        | _ ->
            cmp >= 0
            &&
            if ra > 0 then same_major
            else if parts = 1 then a = 0
            else if rb > 0 then same_minor
            else if parts = 2 then same_minor
            else cmp = 0)
  | _ -> false

let valid_version_req req = parse_semver (snd (split_req req)) <> None

let registry_dir root =
  match Sys.getenv_opt "VA_REGISTRY" with
  | Some dir when dir <> "" -> dir
  | _ -> Filename.concat root "registry"

let is_http_registry dir =
  String.starts_with ~prefix:"http://" dir
  || String.starts_with ~prefix:"https://" dir

let shell_quote text =
  "'" ^ String.concat "'\\''" (String.split_on_char '\'' text) ^ "'"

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
  name <> ""
  && String.for_all
       (fun c ->
         between c 'a' 'z' || between c 'A' 'Z' || between c '0' '9' || c = '-'
         || c = '_')
       name
