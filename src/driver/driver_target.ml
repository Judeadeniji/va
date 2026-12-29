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
      else if
        config.freestanding
        && Target.uses_libc { target with Target.freestanding = false }
      then
        Error
          (Printf.sprintf
             "error: --freestanding cannot be combined with the %s ABI: a \
              freestanding build links no libc. Drop --freestanding for a \
              hosted libc build, or use an ABI of none, for example --target \
              %s-%s-none"
             (Target.abi_to_string target.abi)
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
      else if
        config.link_static
        && (not (Target.uses_libc target))
        && not (target.os = Target.Linux && target.abi = Target.Abi_none)
      then
        Error
          (Printf.sprintf
             "error: --static needs a statically linked libc, but target %s \
              has ABI %s, which links no libc. Drop --static, or use a Linux \
              gnu or musl target for a static libc build (Linux none is \
              already static)"
             (Target.target_name target)
             (Target.abi_to_string target.abi))
      else Ok { target; arch_source; os_source; abi_source; manifest_path }

let target_of_config config =
  match resolve config with
  | Ok r -> r.target
  | Error msg ->
      prerr_endline msg;
      exit 2

let describe r =
  let t = r.target in
  [
    "target: " ^ Target.target_name t;
    "arch: " ^ Target.arch_to_string t.arch ^ " (from " ^ r.arch_source ^ ")";
    "os: " ^ Target.os_to_string t.os ^ " (from " ^ r.os_source ^ ")";
    "abi: " ^ Target.abi_to_string t.abi ^ " (from " ^ r.abi_source ^ ")";
    "optimize: " ^ Target.optimize_to_string t.optimize;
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
