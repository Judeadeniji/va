open Va_base

type resolution = {
  target : Target.t;
  arch_source : string;
  os_source : string;
  abi_source : string;
  manifest_path : string option;
}

let host_target () =
  (* Host arch/OS only; the ABI is always [none] unless a flag or the
     manifest opts into a C library. Unknown hosts fall back to the
     historical x86_64-linux default rather than guessing an ABI. *)
  let uname args =
    try
      let ic = Unix.open_process_in ("uname " ^ args ^ " 2>/dev/null") in
      let line = try input_line ic with End_of_file -> "" in
      ignore (Unix.close_process_in ic);
      String.trim line
    with Unix.Unix_error _ -> ""
  in
  let os =
    match String.lowercase_ascii (uname "-s") with
    | "linux" -> Target.Linux
    | "darwin" -> Target.Macos
    | "freebsd" -> Target.Freebsd
    | s
      when String.starts_with ~prefix:"mingw" s
           || String.starts_with ~prefix:"msys" s
           || String.starts_with ~prefix:"cygwin" s ->
        Target.Windows
    | _ -> Target.default.os
  in
  let arch =
    match uname "-m" with
    | "x86_64" | "amd64" -> Target.X86_64
    | "aarch64" | "arm64" -> Target.Aarch64
    | "riscv64" -> Target.Riscv64
    | "i386" | "i686" -> Target.X86
    | "armv7l" | "arm" -> Target.Arm
    | _ -> Target.default.arch
  in
  Target.make ~arch ~os ~abi:Target.Abi_none

let manifest_for (config : Cli.config) =
  let start =
    match config.source with
    | Some file ->
        let dir = Filename.dirname file in
        if Filename.is_relative dir then Filename.concat (Sys.getcwd ()) dir
        else dir
    | None -> Sys.getcwd ()
  in
  Driver_package.find_manifest_from start

let manifest_default config =
  match manifest_for config with
  | None -> Ok (None, None)
  | Some path -> (
      match Driver_package.parse_manifest path with
      | Error msg -> Error msg
      | Ok (manifest, errors) -> (
          (* Only [targets] errors block resolution; dependency and
             lockfile errors are reported by manifest validation on
             the build path. *)
          let target_errors =
            List.filter
              (fun e ->
                let contains needle =
                  let n = String.length needle and m = String.length e in
                  let rec go i =
                    i + n <= m && (String.sub e i n = needle || go (i + 1))
                  in
                  go 0
                in
                contains "[targets]")
              errors
          in
          match target_errors with
          | _ :: _ -> Error (String.concat "\n" target_errors)
          | [] -> (
              match manifest.Driver_package.mdefault_target with
              | None -> Ok (Some path, None)
              | Some text -> (
                  match Target.parse text with
                  | Some target -> Ok (Some path, Some target)
                  | None ->
                      Error
                        ("error[E0202]: [targets] default `" ^ text ^ "` in "
                       ^ path ^ " is not a valid full target triple")))))

let resolve (config : Cli.config) =
  match manifest_default config with
  | Error _ as e -> e
  | Ok (manifest_path, manifest_target) ->
      let manifest_source =
        match manifest_path with
        | Some path -> "manifest [targets] default in " ^ path
        | None -> "manifest [targets] default"
      in
      let base, arch_source, os_source, abi_source =
        match config.target with
        | Some flag ->
            if config.target_explicit_abi then
              (flag, "--target flag", "--target flag", "--target flag")
            else
              let abi, abi_source =
                match manifest_target with
                | Some m when m.Target.os = flag.os ->
                    (m.abi, manifest_source ^ " (flag named no ABI, OS matches)")
                | Some _ ->
                    ( Target.default_abi flag.os,
                      "OS default (manifest default is for another OS)" )
                | None -> (Target.default_abi flag.os, "OS default")
              in
              ( { flag with Target.abi },
                "--target flag",
                "--target flag",
                abi_source )
        | None -> (
            match manifest_target with
            | Some m -> (m, manifest_source, manifest_source, manifest_source)
            | None ->
                let host = host_target () in
                ( host,
                  "host default",
                  "host default",
                  "host default (no libc unless opted in)" ))
      in
      let target =
        {
          base with
          Target.optimize = config.optimize;
          freestanding = config.freestanding;
          link_static = config.link_static;
          cpu = config.cpu;
        }
      in
      if not (Target.valid_abi target.os target.abi) then
        Error
          (Printf.sprintf
             "error: target %s names ABI %s, which does not exist for %s. \
              Linux takes gnu, musl, or none; Windows takes msvc or none; \
              other systems take none. For example --target %s-%s-none"
             (Target.target_name target)
             (Target.abi_to_string target.abi)
             (Target.os_to_string target.os)
             (Target.arch_to_string target.arch)
             (Target.os_to_string target.os))
      else if config.link_static && target.os = Target.Macos then
        Error
          "error: --static is not available on macOS: libSystem is always \
           linked dynamically as the OS interface. Drop --static, or target \
           Linux with a gnu or musl ABI for a static libc build"
      else if
        config.link_static && target.os = Target.Windows
        && target.abi = Target.Msvc
      then
        Error
          "error: --static with the msvc ABI (static CRT) is not implemented \
           yet, and msvc linking is unverified without a Windows SDK. Drop \
           --static for the dynamic UCRT, or use abi none for kernel32 only"
      else Ok { target; arch_source; os_source; abi_source; manifest_path }

let target_of_config config =
  match resolve config with
  | Ok r -> r.target
  | Error msg ->
      prerr_endline msg;
      exit 2

(* For the language server: an invalid workspace manifest is a
   diagnostic to show in the editor, not a reason to refuse to
   start. Fall back to the host target; manifest errors still
   surface through manifest diagnostics. *)
let target_of_config_lenient config =
  match resolve config with
  | Ok r -> r.target
  | Error _ ->
      {
        (host_target ()) with
        Target.optimize = config.optimize;
        freestanding = config.freestanding;
        link_static = config.link_static;
        cpu = config.cpu;
      }

let describe r =
  let t = r.target in
  [
    "target: " ^ Target.target_name t;
    "arch: " ^ Target.arch_to_string t.arch ^ " (from " ^ r.arch_source ^ ")";
    "os: " ^ Target.os_to_string t.os ^ " (from " ^ r.os_source ^ ")";
    "abi: " ^ Target.abi_to_string t.abi ^ " (from " ^ r.abi_source ^ ")";
    "optimize: " ^ Target.optimize_to_string t.optimize;
    ("cpu: "
    ^
    match t.cpu with
    | Some cpu -> cpu ^ " (from --cpu flag)"
    | None -> "portable baseline for the target (no --cpu given)");
    "linkage: " ^ Target.linkage t;
    (if Target.uses_libc t then
       "libc: linked (opted in by the " ^ Target.abi_to_string t.abi
       ^ " ABI; runtime uses libc startup and pthread threading)"
     else "libc: not linked");
  ]
  @
  if t.os = Target.Windows && t.abi = Target.Msvc then
    [ "note: msvc/UCRT linking is unverified until tested with a Windows SDK" ]
  else []

type check_plan = {
  plan_targets : Target.t list;
  plan_notes : string list;
  plan_declared : string list;
}

let canonical_triple text = Option.map Target.target_name (Target.parse text)

(* Dependency target promises: a dependency declaring [targets]
   supported must cover every project target it is included for. A
   dependency declaring none is unspecified, not an error: it is
   checked against the project targets and that is printed, never
   silently assumed. *)
let dependency_notes ~declared:_declared manifest_path plan_targets =
  let root = Filename.dirname manifest_path in
  let included =
    List.concat_map
      (fun target ->
        match Driver_package.parse_manifest ~target manifest_path with
        | Error _ -> []
        | Ok (manifest, _) ->
            List.map
              (fun (dep : Driver_package.dep) -> (dep, target))
              manifest.Driver_package.mdeps)
      plan_targets
  in
  let dep_names =
    List.sort_uniq String.compare
      (List.map (fun (dep, _) -> dep.Driver_package.dname) included)
  in
  let notes = ref [] and errors = ref [] in
  List.iter
    (fun name ->
      let entries =
        List.filter (fun (dep, _) -> dep.Driver_package.dname = name) included
      in
      let dep = fst (List.hd entries) in
      let dep_root =
        match dep.dpath with
        | Some path ->
            Some
              (if Filename.is_relative path then Filename.concat root path
               else path)
        | None ->
            if dep.dgit <> None || dep.durl <> None then
              Some (Filename.concat (Filename.concat root ".va-deps") name)
            else Driver_package_ops.resolve_registry_dep root dep
      in
      match dep_root with
      | None -> ()
      | Some dep_root -> (
          let dep_manifest = Filename.concat dep_root "va.toml" in
          if not (Sys.file_exists dep_manifest) then
            notes :=
              Printf.sprintf
                "note: dependency `%s` declares no supported targets \
                 (unspecified); checking it against the project targets"
                name
              :: !notes
          else
            match Driver_package.parse_manifest dep_manifest with
            | Error _ -> ()
            | Ok (manifest, _) -> (
                match manifest.Driver_package.msupported_targets with
                | [] ->
                    notes :=
                      Printf.sprintf
                        "note: dependency `%s` declares no supported targets \
                         (unspecified); checking it against the project \
                         targets"
                        name
                      :: !notes
                | declared ->
                    let declared = List.filter_map canonical_triple declared in
                    List.iter
                      (fun (_, target) ->
                        let triple = Target.target_name target in
                        if not (List.mem triple declared) then
                          errors :=
                            Printf.sprintf
                              "error: dependency `%s` does not support target \
                               `%s`. It declares supported targets: %s. Remove \
                               `%s` from [targets] supported in va.toml, or \
                               make `%s` a target-specific dependency"
                              name triple
                              (String.concat ", " declared)
                              triple name
                            :: !errors)
                      entries)))
    dep_names;
  (List.rev !notes, List.rev !errors)

let check_plan (config : Cli.config) =
  match resolve config with
  | Error _ as e -> e
  | Ok resolution -> (
      let resolved = resolution.target in
      let finish targets notes declared =
        match resolution.manifest_path with
        | None ->
            Ok
              {
                plan_targets = targets;
                plan_notes = notes;
                plan_declared = declared;
              }
        | Some manifest_path -> (
            let dep_notes, dep_errors =
              dependency_notes ~declared manifest_path targets
            in
            match dep_errors with
            | _ :: _ -> Error (String.concat "\n" dep_errors)
            | [] ->
                Ok
                  {
                    plan_targets = targets;
                    plan_notes =
                      (notes @ if declared = [] then [] else dep_notes);
                    plan_declared = declared;
                  })
      in
      match resolution.manifest_path with
      | None -> finish [ resolved ] [] []
      | Some manifest_path -> (
          match Driver_package.parse_manifest manifest_path with
          | Error msg -> Error msg
          | Ok (manifest, errors) -> (
              let target_errors =
                List.filter
                  (fun e ->
                    let contains needle =
                      let n = String.length needle and m = String.length e in
                      let rec go i =
                        i + n <= m && (String.sub e i n = needle || go (i + 1))
                      in
                      go 0
                    in
                    contains "[targets]")
                  errors
              in
              match target_errors with
              | _ :: _ -> Error (String.concat "\n" target_errors)
              | [] -> (
                  let declared =
                    List.fold_left
                      (fun acc triple ->
                        if List.mem triple acc then acc else acc @ [ triple ])
                      []
                      (List.filter_map canonical_triple
                         manifest.Driver_package.msupported_targets)
                  in
                  let declared_targets =
                    List.filter_map
                      (fun triple ->
                        Option.map
                          (fun t ->
                            {
                              t with
                              Target.optimize = config.optimize;
                              freestanding = config.freestanding;
                              link_static = config.link_static;
                              cpu = config.cpu;
                            })
                          (Target.parse triple))
                      declared
                  in
                  let not_checked targets =
                    List.filter
                      (fun triple ->
                        not
                          (List.exists
                             (fun t -> Target.target_name t = triple)
                             targets))
                      declared
                  in
                  match config.target with
                  | Some _ ->
                      let skipped = not_checked [ resolved ] in
                      finish [ resolved ]
                        (if skipped = [] then []
                         else
                           [
                             Printf.sprintf
                               "note: check narrowed to %s by --target; \
                                declared targets not checked: %s"
                               (Target.target_name resolved)
                               (String.concat ", " skipped);
                           ])
                        declared
                  | None -> (
                      match
                        ( declared,
                          Option.value manifest.mcheck_targets ~default:"all" )
                      with
                      | [], _ -> finish [ resolved ] [] declared
                      | _, "none" ->
                          finish [ resolved ]
                            [
                              Printf.sprintf
                                "note: declared targets not checked ([targets] \
                                 check = \"none\"): %s"
                                (String.concat ", " declared);
                            ]
                            declared
                      | _, "host" ->
                          let host =
                            {
                              (host_target ()) with
                              Target.optimize = config.optimize;
                              freestanding = config.freestanding;
                              link_static = config.link_static;
                              cpu = config.cpu;
                            }
                          in
                          let skipped = not_checked [ host ] in
                          finish [ host ]
                            (if skipped = [] then []
                             else
                               [
                                 Printf.sprintf
                                   "note: [targets] check = \"host\"; declared \
                                    targets not checked: %s"
                                   (String.concat ", " skipped);
                               ])
                            declared
                      | _, _ -> finish declared_targets [] declared)))))
