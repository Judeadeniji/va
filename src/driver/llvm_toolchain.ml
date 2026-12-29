open Va_base

(** Resolve an LLVM tool without requiring it on PATH: $VA_LLVM_DIR first, then
    PATH, then versioned names, then the usual install prefixes (LLVM 23.1.x,
    D-CMP-3). *)
let resolve_tool name =
  let executable path =
    try
      Unix.access path [ Unix.X_OK ];
      true
    with Unix.Unix_error _ -> false
  in
  let in_dir dir = Filename.concat dir name in
  let from_env =
    match Sys.getenv_opt "VA_LLVM_DIR" with
    | Some dir when executable (in_dir dir) -> Some (in_dir dir)
    | _ -> None
  in
  let from_path =
    match Sys.getenv_opt "PATH" with
    | None -> None
    | Some path ->
        String.split_on_char ':' path
        |> List.find_map (fun dir ->
            let candidate = in_dir dir in
            if dir <> "" && executable candidate then Some candidate else None)
  in
  let versioned =
    List.find_map
      (fun suffix ->
        let candidate = name ^ suffix in
        match Sys.getenv_opt "PATH" with
        | None -> None
        | Some path ->
            String.split_on_char ':' path
            |> List.find_map (fun dir ->
                let full = Filename.concat dir candidate in
                if dir <> "" && executable full then Some full else None))
      [ "-23"; "-23.1" ]
  in
  let prefixes =
    [
      "/usr/lib/llvm-23/bin";
      "/usr/lib/llvm-23.1/bin";
      "/opt/homebrew/opt/llvm@23/bin";
      "/usr/local/opt/llvm@23/bin";
    ]
  in
  let from_prefix =
    List.find_map
      (fun dir ->
        let candidate = in_dir dir in
        if executable candidate then Some candidate else None)
      prefixes
  in
  match from_env with
  | Some _ as found -> found
  | None -> (
      match from_path with
      | Some _ as found -> found
      | None -> (
          match versioned with Some _ as found -> found | None -> from_prefix))

let run_command prog args =
  let prog = Option.value (resolve_tool prog) ~default:prog in
  let argv = Array.of_list (prog :: args) in
  try
    let pid =
      Unix.create_process prog argv Unix.stdin Unix.stdout Unix.stderr
    in
    match snd (Unix.waitpid [] pid) with
    | Unix.WEXITED 0 -> Ok ()
    | Unix.WEXITED code ->
        Error (Printf.sprintf "%s failed with exit status %d" prog code)
    | Unix.WSIGNALED signal ->
        Error (Printf.sprintf "%s terminated by signal %d" prog signal)
    | Unix.WSTOPPED signal ->
        Error (Printf.sprintf "%s stopped by signal %d" prog signal)
  with Unix.Unix_error (err, fn, _arg) ->
    Error
      (Printf.sprintf "could not run %s (%s): %s" prog fn
         (Unix.error_message err))

let write_file path contents =
  try
    Out_channel.with_open_bin path (fun oc ->
        Out_channel.output_string oc contents);
    Ok ()
  with Sys_error msg -> Error msg

let with_temp_file suffix f =
  let path = Filename.temp_file "va-" suffix in
  Fun.protect
    ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
    (fun () -> f path)

(* Libc linking (decision 0079): selecting gnu/musl is the opt-in and
   auto-links that libc from a sysroot, failing plainly when it cannot
   be found, never silently falling back to a no-libc link. Search
   order: $VA_SYSROOT, then the usual multiarch and musl prefixes.
   [none] links no libc; asking for -lc there is an error naming the
   fix, because the ABI fact must report what was actually linked. *)
let libc_triple_dirs (target : Target.t) =
  let arch =
    match (target.arch, target.abi) with
    | Target.X86_64, Target.Gnu -> "x86_64-linux-gnu"
    | Target.Aarch64, Target.Gnu -> "aarch64-linux-gnu"
    | Target.Riscv64, Target.Gnu -> "riscv64-linux-gnu"
    | Target.X86, Target.Gnu -> "i386-linux-gnu"
    | Target.Arm, Target.Gnu -> "arm-linux-gnueabihf"
    | Target.X86_64, Target.Musl -> "x86_64-linux-musl"
    | Target.Aarch64, Target.Musl -> "aarch64-linux-musl"
    | Target.Riscv64, Target.Musl -> "riscv64-linux-musl"
    | Target.X86, Target.Musl -> "i386-linux-musl"
    | Target.Arm, Target.Musl -> "arm-linux-musleabihf"
    | _ -> "unknown-linux"
  in
  let roots =
    match Sys.getenv_opt "VA_SYSROOT" with
    | Some root when root <> "" -> [ root ]
    | _ -> [ "/usr"; ""; "/usr/local" ]
  in
  List.concat_map
    (fun root ->
      [
        root ^ "/lib/" ^ arch;
        root ^ "/usr/lib/" ^ arch;
        root ^ "/lib";
        root ^ "/usr/lib";
        root ^ "/" ^ arch ^ "/lib";
      ])
    roots

let find_in_dirs dirs names =
  List.find_map
    (fun dir ->
      List.find_map
        (fun name ->
          let path = Filename.concat dir name in
          if Sys.file_exists path then Some path else None)
        names)
    dirs

let dynamic_linker (target : Target.t) dirs =
  let names =
    match (target.arch, target.abi) with
    | Target.X86_64, Target.Gnu -> [ "ld-linux-x86-64.so.2" ]
    | Target.Aarch64, Target.Gnu -> [ "ld-linux-aarch64.so.1" ]
    | Target.Riscv64, Target.Gnu -> [ "ld-linux-riscv64-lp64d.so.1" ]
    | Target.X86, Target.Gnu -> [ "ld-linux.so.2" ]
    | Target.Arm, Target.Gnu -> [ "ld-linux-armhf.so.3" ]
    | Target.X86_64, Target.Musl -> [ "ld-musl-x86_64.so.1" ]
    | Target.Aarch64, Target.Musl -> [ "ld-musl-aarch64.so.1" ]
    | Target.Riscv64, Target.Musl -> [ "ld-musl-riscv64.so.1" ]
    | Target.X86, Target.Musl -> [ "ld-musl-i386.so.1" ]
    | Target.Arm, Target.Musl -> [ "ld-musl-armhf.so.1" ]
    | _ -> []
  in
  let extra =
    match Sys.getenv_opt "VA_SYSROOT" with
    | Some root when root <> "" -> [ root ^ "/lib"; root ^ "/lib64"; root ]
    | _ -> [ "/lib64"; "/lib"; "/usr/lib" ]
  in
  find_in_dirs (dirs @ extra) names

let link_linux_libc ~libs (target : Target.t) ~obj ~output =
  let dirs = libc_triple_dirs target in
  let abi = Target.abi_to_string target.abi in
  let missing what =
    Error
      (Printf.sprintf
         "error: target %s opts into %s libc, but %s was not found, so the \
          program cannot link the libc it asked for. Searched: %s. Install the \
          %s development files or point VA_SYSROOT at a sysroot containing \
          them, or build with --target %s-%s-none for no libc"
         (Target.target_name target)
         abi what (String.concat ", " dirs) abi
         (Target.arch_to_string target.arch)
         (Target.os_to_string target.os))
  in
  let crt1 = find_in_dirs dirs [ "crt1.o" ] in
  let crti = find_in_dirs dirs [ "crti.o" ] in
  let crtn = find_in_dirs dirs [ "crtn.o" ] in
  let libc =
    find_in_dirs dirs
      (if target.link_static then [ "libc.a" ] else [ "libc.so"; "libc.so.6" ])
  in
  match (crt1, crti, crtn, libc) with
  | None, _, _, _ -> missing "the C startup file crt1.o"
  | _, None, _, _ -> missing "the C startup file crti.o"
  | _, _, None, _ -> missing "the C startup file crtn.o"
  | _, _, _, None ->
      missing
        (if target.link_static then "a static libc (libc.a)"
         else "libc (libc.so)")
  | Some crt1, Some crti, Some crtn, Some libc -> (
      let interp =
        if target.link_static then Ok None
        else
          match dynamic_linker target dirs with
          | Some path -> Ok (Some path)
          | None -> missing "the dynamic linker for this libc"
      in
      match interp with
      | Error _ as e -> e
      | Ok interp ->
          let extra_libs =
            List.filter (fun l -> l <> "c" && l <> "pthread") libs
          in
          (* Static glibc archives reference the GCC unwind and
             arithmetic helpers; pull them into the group when the
             sysroot provides them. *)
          let gcc_libs =
            if not target.link_static then []
            else
              let gcc_dirs =
                List.concat_map
                  (fun root ->
                    let base = root ^ "/lib/gcc" in
                    match Sys.readdir base with
                    | triples ->
                        Array.to_list triples
                        |> List.concat_map (fun triple ->
                            let dir = Filename.concat base triple in
                            match Sys.readdir dir with
                            | versions ->
                                Array.to_list versions
                                |> List.map (Filename.concat dir)
                            | exception Sys_error _ -> [])
                    | exception Sys_error _ -> [])
                  (match Sys.getenv_opt "VA_SYSROOT" with
                  | Some root when root <> "" -> [ root; root ^ "/usr" ]
                  | _ -> [ "/usr" ])
              in
              List.filter_map
                (fun name -> find_in_dirs gcc_dirs [ name ])
                [ "libgcc_eh.a"; "libgcc.a" ]
          in
          let pthread =
            find_in_dirs dirs
              (if target.link_static then [ "libpthread.a" ]
               else [ "libpthread.so"; "libpthread.so.0" ])
          in
          let search_args =
            List.concat_map
              (fun d -> if Sys.file_exists d then [ "-L" ^ d ] else [])
              dirs
          in
          run_command "ld.lld"
            ((match interp with
               | Some path -> [ "--dynamic-linker"; path ]
               | None -> [ "-static" ])
            @ [ crt1; crti; obj ] @ search_args
            @ (if target.link_static then [ "--start-group" ] else [])
            @ [ libc ]
            @ (match pthread with Some p -> [ p ] | None -> [])
            @ gcc_libs
            @ List.map (fun l -> "-l" ^ l) extra_libs
            @ (if target.link_static then [ "--end-group" ] else [])
            @ [ crtn; "-o"; output ]))

let rec link ?(libs = []) (target : Target.t) ~obj ~output =
  if List.mem "c" libs && not (Target.uses_libc target) then
    Error
      (Printf.sprintf
         "error: -lc asks to link libc, but target %s has ABI %s, which links \
          no libc, and builtin.abi must report what was actually linked. Opt \
          into libc with the ABI instead, for example --target %s-linux-gnu, \
          or drop -lc"
         (Target.target_name target)
         (Target.abi_to_string target.abi)
         (Target.arch_to_string target.arch))
  else if
    target.link_static && target.os = Target.Linux
    && target.abi = Target.Abi_none
  then
    (* Linux none is already static; --static is a no-op there. *)
    link ~libs { target with link_static = false } ~obj ~output
  else
    match (target.arch, target.os) with
    | Target.Wasm32, _ ->
        run_command "wasm-ld"
          [
            "--no-entry"; "--export-all"; "--allow-undefined"; "-o"; output; obj;
          ]
    | _, Target.Linux when Target.uses_libc target ->
        link_linux_libc ~libs target ~obj ~output
    | _, _ -> (
        match target.os with
        | Target.Linux | Target.Freebsd | Target.Wasi | Target.Freestanding ->
            run_command "ld.lld"
              ([ "-e"; Target.entry_symbol target; "-o"; output; obj ]
              @ (if libs <> [] && target.arch = Target.X86_64 then
                   [ "--dynamic-linker"; "/lib64/ld-linux-x86-64.so.2" ]
                 else [])
              @ List.concat_map
                  (fun d -> if Sys.file_exists d then [ "-L" ^ d ] else [])
                  [
                    "/usr/lib/x86_64-linux-gnu";
                    "/lib/x86_64-linux-gnu";
                    "/usr/lib/aarch64-linux-gnu";
                    "/usr/lib";
                    "/lib";
                  ]
              @ List.map (fun l -> "-l" ^ l) libs)
        | Target.Macos ->
            (* macOS none: dynamic libSystem as the OS interface only.
               There is no fully static macOS binary and no libc
               opt-in on this target. *)
            run_command "ld64.lld"
              ([
                 "-arch";
                 (match target.arch with
                 | Target.Aarch64 -> "arm64"
                 | _ -> "x86_64");
                 "-platform_version";
                 "macos";
                 "11.0";
                 "11.0";
                 "-e";
                 "__start";
                 "-o";
                 output;
                 obj;
                 "-lSystem";
               ]
              @ List.concat_map (fun l -> [ "-l" ^ l ]) libs)
        | Target.Windows ->
            (* Default Windows is abi none: kernel32 only, no CRT. The
               .def stubs cover the kernel32 symbols the runtime uses
               and lld-link synthesizes the import library. Selecting
               msvc is the explicit CRT opt-in and links ucrt.lib from
               the SDK; that path is unverified until tested with a
               Windows SDK. User -l libs pass through as <lib>.lib. *)
            with_temp_file ".def" (fun def_file ->
                with_temp_file ".lib" (fun import_lib ->
                    Result.bind
                      (write_file def_file
                         "LIBRARY kernel32\n\
                          EXPORTS\n\
                         \  ExitProcess\n\
                         \  GetStdHandle\n\
                         \  GetConsoleMode\n\
                         \  WriteFile\n\
                         \  VirtualAlloc\n\
                         \  VirtualFree\n\
                         \  GetSystemInfo\n\
                         \  CreateThread\n\
                         \  WaitForSingleObject\n\
                         \  GetLastError\n") (fun () ->
                        Result.bind
                          (run_command "llvm-dlltool"
                             [
                               "-m";
                               "i386:x86-64";
                               "-d";
                               def_file;
                               "-l";
                               import_lib;
                             ])
                          (fun () ->
                            run_command "lld-link"
                              ([
                                 "/entry:" ^ Target.entry_symbol target;
                                 "/subsystem:console";
                                 "/nodefaultlib";
                                 ("/machine:"
                                 ^
                                 match target.arch with
                                 | Target.Aarch64 -> "arm64"
                                 | Target.X86 -> "x86"
                                 | _ -> "x64");
                                 "/out:" ^ output;
                                 obj;
                                 import_lib;
                               ]
                              @ (match target.abi with
                                | Target.Msvc -> [ "ucrt.lib" ]
                                | Target.Gnu | Target.Musl | Target.Abi_none ->
                                    [])
                              @ List.map (fun l -> l ^ ".lib") libs))))))

(* Release modes run the matching default opt pipeline (inlining,
   mem2reg, SROA) before llc; debug is verify-only so backtraces and
   panic locations stay literal. llc accepts only -O0..-O3, so
   release-small pairs the O1 pipeline with llc -O1. *)
let llc_level (target : Target.t) =
  match target.optimize with
  | Target.Debug -> "-O0"
  | Target.Release_safe -> "-O2"
  | Target.Release_fast -> "-O3"
  | Target.Release_small -> "-O1"

let opt_passes (target : Target.t) =
  match target.optimize with
  | Target.Debug -> "-passes=verify"
  | Target.Release_safe -> "-passes=default<O2>"
  | Target.Release_fast -> "-passes=default<O3>"
  | Target.Release_small -> "-passes=default<O1>"

let build ~on_phase ~libs ~(target : Target.t) ~llvm_ir ~output =
  let timed phase f =
    match on_phase with
    | None -> f ()
    | Some on_phase ->
        let started = Unix.gettimeofday () in
        let result = f () in
        on_phase phase (Unix.gettimeofday () -. started);
        result
  in
  with_temp_file ".ll" (fun input_ll ->
      with_temp_file ".ll" (fun verified_ll ->
          with_temp_file ".o" (fun obj ->
              Result.bind (write_file input_ll llvm_ir) (fun () ->
                  Result.bind
                    (timed Driver_timing.Opt (fun () ->
                         run_command "opt"
                           [
                             opt_passes target;
                             "-S";
                             input_ll;
                             "-o";
                             verified_ll;
                           ]))
                    (fun () ->
                      Result.bind
                        (timed Driver_timing.Llc (fun () ->
                             run_command "llc"
                               [
                                 "-filetype=obj";
                                 llc_level target;
                                 "-o";
                                 obj;
                                 verified_ll;
                               ]))
                        (fun () ->
                          timed Driver_timing.Link (fun () ->
                              link ~libs target ~obj ~output)))))))

let emit_asm ~target ~llvm_ir ~output =
  with_temp_file ".ll" (fun ll ->
      match write_file ll llvm_ir with
      | Error _ as e -> e
      | Ok () -> (
          match run_command "opt" [ opt_passes target; "-S"; ll; "-o"; ll ] with
          | Error _ as e -> e
          | Ok () ->
              run_command "llc"
                [
                  "-mtriple=" ^ Target.triple target;
                  llc_level target;
                  "-filetype=asm";
                  ll;
                  "-o";
                  output;
                ]))
