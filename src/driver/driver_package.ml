(* Package manifest: va.toml parsing and SemVer checks. Registry
   resolution, fetching, hashes, and va.lock: Driver_package_ops. *)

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
  mwarnings : string list;
}

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let write_file path text =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)

let between c lo hi = c >= lo && c <= hi
let words text = String.split_on_char ' ' text

let quoted_values text =
  let rec go acc = function
    | _ :: v :: rest -> go (v :: acc) rest
    | _ -> List.rev acc
  in
  go [] (String.split_on_char '"' text)

let extract_key value key =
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
  go (String.split_on_char '"' value)

(* Target predicates in [target.'cfg(...)'.dependencies]: os/arch/
   family/endian/pointer_width comparisons, bare unix/windows, and
   all/any/not. Anything else errors plainly, never silently dropped. *)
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
type section =
  | Root
  | Extension
  | Package
  | Deps of bool * string option
  | Native
  | Alias
  | Targets
  | Unknown_section

let classify_section (target : Va_base.Target.t) header errors =
  let unsupported () =
    errors :=
      Printf.sprintf
        "error[E0202]: unsupported section %s in va.toml, so nothing in it \
         would take effect. Supported sections are [package], [dependencies], \
         [alias], [native], [targets], and target-specific dependencies like \
         [target.'cfg(os = \"linux\")'.dependencies]"
        header
      :: !errors;
    Unknown_section
  in
  match header with
  | "[package]" -> Package
  | h when String.starts_with ~prefix:"[x-" h -> Extension
  | "[dependencies]" -> Deps (true, None)
  | "[native]" -> Native
  | "[alias]" -> Alias
  | "[targets]" -> Targets
  | _ ->
      let prefix = "[target." and suffix = ".dependencies]" in
      if
        String.starts_with ~prefix header
        && String.ends_with ~suffix header
        && String.length header > String.length prefix + String.length suffix
      then
        let middle =
          String.trim
            (String.sub header (String.length prefix)
               (String.length header - String.length prefix
              - String.length suffix))
        in
        let len = String.length middle in
        let unquoted =
          if
            len >= 2
            && ((middle.[0] = '\'' && middle.[len - 1] = '\'')
               || (middle.[0] = '"' && middle.[len - 1] = '"'))
          then Some (String.sub middle 1 (len - 2))
          else None
        in
        match unquoted with
        | Some inner
          when String.starts_with ~prefix:"cfg(" inner
               && String.ends_with ~suffix:")" inner -> (
            match
              eval_cfg target (String.sub inner 4 (String.length inner - 5))
            with
            | Ok matches -> Deps (matches, Some inner)
            | Error msg ->
                errors := msg :: !errors;
                Unknown_section)
        | _ -> (
            (* Cargo-style triple: [target.x86_64-linux.dependencies]. *)
            match Va_base.Target.parse middle with
            | Some wanted ->
                let abi_matches =
                  (* An ABI in the section name must match; without one,
                     any ABI for that arch and OS matches. *)
                  match String.split_on_char '-' middle with
                  | [ _; _; _ ] -> wanted.abi = target.Va_base.Target.abi
                  | _ -> true
                in
                Deps
                  ( wanted.os = target.Va_base.Target.os
                    && wanted.arch = target.Va_base.Target.arch
                    && abi_matches,
                    Some middle )
            | None -> unsupported ())
      else unsupported ()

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

let parse_dep errors key value =
  let bare =
    if String.contains value '{' then None
    else match quoted_values value with v :: _ -> Some v | [] -> None
  in
  let is_version_text v =
    v <> ""
    && (between v.[0] '0' '9' || List.mem v.[0] [ '^'; '~'; '>'; '<'; '=' ])
  in
  let known = words "path version git rev tag branch url sha256" in
  (if String.contains value '{' then
     let inner =
       match (String.index_opt value '{', String.rindex_opt value '}') with
       | Some a, Some b when b > a -> String.sub value (a + 1) (b - a - 1)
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
                   "error[E0202]: dependency `%s` has unknown key `%s` in \
                    va.toml. Known keys: %s"
                   key k (String.concat ", " known)
                 :: !errors
         | [] -> ())
       (String.split_on_char ',' inner));
  let rev = extract_key value "rev" and tag = extract_key value "tag" in
  (match (rev, tag) with
  | Some _, Some _ ->
      errors :=
        Printf.sprintf
          "error[E0202]: dependency `%s` sets both rev and tag in va.toml. \
           Keep only the one that should be checked out"
          key
        :: !errors
  | _ -> ());
  let dep =
    {
      dname = key;
      dpath =
        (match extract_key value "path" with
        | Some _ as p -> p
        | None -> (
            match bare with
            | Some v when is_version_text v -> None
            | other -> other));
      dversion_req =
        (match extract_key value "version" with
        | Some _ as r -> r
        | None -> (
            match bare with
            | Some v when is_version_text v -> Some v
            | _ -> None));
      dgit = extract_key value "git";
      drev = (match rev with Some _ as r -> r | None -> tag);
      dbranch = extract_key value "branch";
      durl = extract_key value "url";
      dsha256 = extract_key value "sha256";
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
      errors :=
        Printf.sprintf
          "error[E0202]: dependency `%s` sets %s in va.toml, so it is not \
           clear where it comes from. Keep only one source"
          key
          (String.concat " and " sources)
        :: !errors
  | [] when dep.dversion_req = None ->
      errors :=
        Printf.sprintf
          "error[E0202]: dependency `%s` in va.toml does not say where it \
           comes from. Give it a path, a version, a git URL with a pinned rev \
           or tag, or a tarball url with a sha256"
          key
        :: !errors
  | _ -> ());
  dep

let stdlib_names_for_manifest =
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
    "process";
    "time";
    "thread";
    "sync";
    "backdrop";
    "testing";
    "debug";
    "sys";
  ]

let parse_manifest_text ?(target = Va_base.Target.default) text =
  let section = ref Root in
  let entry = ref None and bin = ref None and legacy_entry = ref None in
  let warnings = ref [] in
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
  let name = ref None and version = ref None and edition = ref None in
  let deps = ref [] and all_deps = ref [] and aliases = ref [] in
  let native_libs = ref [] and errors = ref [] in
  let default_target = ref None and supported_targets = ref [] in
  let check_targets = ref None in
  List.iter
    (fun raw ->
      let line = String.trim raw in
      if line = "" || String.starts_with ~prefix:"#" line then ()
      else if String.starts_with ~prefix:"[" line then
        let header =
          match String.rindex_opt line ']' with
          | Some close -> String.sub line 0 (close + 1)
          | None -> line
        in
        section := classify_section target header errors
      else
        match String.split_on_char '=' line with
        | key :: rest -> (
            let key = String.trim key in
            let value = String.concat "=" rest in
            match !section with
            | Deps (included, predicate) ->
                (* Standard library packages resolve by name with no
                   declaration. A dependency entry named like one is
                   both a stdlib import and a declared alias, which
                   made resolution depend on which rule fired first;
                   dependencies are for third-party and local
                   packages, so this is an error, not an alias. *)
                (if List.mem key stdlib_names_for_manifest then
                   errors :=
                     Printf.sprintf
                       "error[E0202]: dependency `%s` in va.toml names a \
                        standard library package. Standard library \
                        packages need no declaration: remove this entry \
                        and import it directly with @import(\"%s\"). \
                        Dependencies are for third-party and local \
                        packages; to depend on a different package, \
                        give it an alias that is not a standard \
                        library name"
                       key key
                     :: !errors);
                let dep =
                  { (parse_dep errors key value) with dtarget = predicate }
                in
                (* Every target's dependencies are recorded for the
                   lockfile and pin-checked; only the active target's
                   are built or resolved. *)
                all_deps := dep :: !all_deps;
                if included then
                  if List.exists (fun d -> d.dname = key) !deps then
                    errors :=
                      Printf.sprintf
                        "error[E0202]: duplicate dependency alias `%s` in \
                         va.toml for this target. Rename one of them, or make \
                         their target predicates disjoint"
                        key
                      :: !errors
                  else deps := dep :: !deps
                else errors := dep_pin_errors dep @ !errors
            | Alias -> (
                (* Import shorthand only: [alias] name = "long/target".
                   The name may not shadow a standard library package
                   or repeat; dependency collisions are checked where
                   both lists are known. *)
                match quoted_values value with
                | target :: _ when target <> "" ->
                    if List.mem key stdlib_names_for_manifest then
                      errors :=
                        Printf.sprintf
                          "error[E0202]: alias `%s` in va.toml names a \
                           standard library package, so @import(\"%s\") \
                           would mean two things. Rename the alias"
                          key key
                        :: !errors
                    else if List.mem_assoc key !aliases then
                      errors :=
                        Printf.sprintf
                          "error[E0202]: duplicate alias `%s` in va.toml \
                           [alias]. Keep one target for the name"
                          key
                        :: !errors
                    else aliases := (key, target) :: !aliases
                | _ ->
                    errors :=
                      Printf.sprintf
                        "error[E0202]: alias `%s` in va.toml [alias] must \
                         be a quoted import target, for example %s = \
                         \"src/shared/utils\" or %s = \"mem\""
                        key key key
                      :: !errors)
            | Native ->
                if key = "libs" then native_libs := quoted_values value
                else
                  errors :=
                    Printf.sprintf
                      "error[E0202]: unknown key `%s` in [native] in va.toml. \
                       The only supported key is libs, for example libs = \
                       [\"m\"]"
                      key
                    :: !errors
            | Targets -> (
                match key with
                | "default" -> (
                    match quoted_values value with
                    | v :: _ -> (
                        match String.split_on_char '-' v with
                        | [ _; _; _ ] -> (
                            match Va_base.Target.parse v with
                            | Some t when Va_base.Target.valid_abi t.os t.abi ->
                                if !default_target <> None then
                                  errors :=
                                    "error[E0202]: [targets] default is \
                                     set                                      \
                                     twice in va.toml. Keep one \
                                     default                                      \
                                     target triple" :: !errors
                                else default_target := Some v
                            | Some _ ->
                                errors :=
                                  Printf.sprintf
                                    "error[E0202]: [targets] default `%s` \
                                     in                                      \
                                     va.toml names an ABI that does \
                                     not                                      \
                                     exist for that OS. Linux takes \
                                     gnu,                                      \
                                     musl, or none; Windows takes msvc \
                                     or                                      \
                                     none; other systems take none"
                                    v
                                  :: !errors
                            | None ->
                                errors :=
                                  Printf.sprintf
                                    "error[E0202]: [targets] default `%s` \
                                     in                                      \
                                     va.toml is not a target triple. \
                                     Write                                      \
                                     a full triple, for example default \
                                     =                                      \
                                     \"x86_64-linux-gnu\""
                                    v
                                  :: !errors)
                        | _ ->
                            errors :=
                              Printf.sprintf
                                "error[E0202]: [targets] default `%s` \
                                 in                                  va.toml \
                                 must be a full triple \
                                 including                                  \
                                 the ABI, for example default \
                                 =                                  \
                                 \"x86_64-linux-gnu\" \
                                 or                                  \
                                 \"x86_64-linux-none\""
                                v
                              :: !errors)
                    | [] ->
                        errors :=
                          "error[E0202]: [targets] default in va.toml \
                           needs                            a quoted full \
                           triple, for example default \
                           =                            \"x86_64-linux-gnu\""
                          :: !errors)
                | "supported" ->
                    supported_targets := quoted_values value;
                    List.iter
                      (fun v ->
                        match Va_base.Target.parse v with
                        | Some t
                          when List.length (String.split_on_char '-' v) = 3
                               && Va_base.Target.valid_abi t.os t.abi ->
                            ()
                        | _ ->
                            errors :=
                              Printf.sprintf
                                "error[E0202]: [targets] supported \
                                 entry                                  `%s` \
                                 in va.toml is not a valid full target triple \
                                 including the ABI, for example \
                                 \"x86_64-linux-gnu\" or \"x86_64-linux-none\""
                                v
                              :: !errors)
                      !supported_targets
                | "check" -> (
                    match quoted_values value with
                    | (("all" | "host" | "none") as v) :: _ ->
                        check_targets := Some v
                    | _ ->
                        errors :=
                          "error[E0202]: [targets] check in va.toml must be \
                           \"all\", \"host\", or \"none\", for example check = \
                           \"all\"" :: !errors)
                | _ ->
                    errors :=
                      Printf.sprintf
                        "error[E0202]: unknown key `%s` in [targets] \
                         in                          va.toml. Supported keys \
                         are default, supported, and \
                         check,                          for example default = \
                         \"x86_64-linux-gnu\""
                        key
                      :: !errors)
            | Extension -> ()
            | (Root | Package) as sec -> (
                let known = words "name version edition entry bin" in
                let quoted = quoted_values value in
                let set_path r label =
                  match quoted with
                  | v :: _ when v <> "" && not (Filename.is_relative v = false)
                    ->
                      r := Some v
                  | _ ->
                      errors :=
                        Printf.sprintf
                          "error[E0202]: `%s` in va.toml must be a quoted \
                           relative path inside the package, for example %s = \
                           \"lib.va\""
                          label label
                        :: !errors
                in
                match key with
                | "name" | "version" | "edition" -> (
                    match quoted with
                    | v :: _ -> (
                        match key with
                        | "name" -> name := Some v
                        | "version" -> version := Some v
                        | _ -> edition := Some v)
                    | [] ->
                        errors :=
                          Printf.sprintf
                            "error[E0202]: `%s` in va.toml must be a quoted \
                             string"
                            key
                          :: !errors)
                | "entry" when sec = Package ->
                    (match quoted with
                    | v :: _ -> legacy_entry := Some v
                    | [] -> legacy_entry := Some "");
                    warnings :=
                      "warning[W0202]: `entry` under [package] in va.toml is \
                       deprecated; entry belongs in the root table. Run `va \
                       fix va.toml` to move it. This becomes an error in VA \
                       0.2.0" :: !warnings
                | "entry" -> set_path entry "entry"
                | "bin" when sec = Root -> set_path bin "bin"
                | _ when sec = Root && String.starts_with ~prefix:"x-" key -> ()
                | _ ->
                    warnings :=
                      Printf.sprintf
                        "warning[W0202]: unknown key `%s` in va.toml%s. It is \
                         ignored; extension keys start with `x-`"
                        key (suggest key known)
                      :: !warnings)
            | Unknown_section -> ())
        | [] -> ())
    (String.split_on_char '\n' text);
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
