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

let link ?(libs = []) (target : Target.t) ~obj ~output =
  match (target.arch, target.os) with
  | Target.Wasm32, _ ->
      run_command "wasm-ld"
        [ "--no-entry"; "--export-all"; "--allow-undefined"; "-o"; output; obj ]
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
          run_command "ld64.lld"
            [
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
            ]
      | Target.Windows ->
          (* Default Windows is abi none: kernel32 only, no CRT. The
         .def stubs cover the kernel32 symbols the runtime uses and
         lld-link synthesizes the import library (D-CMP-3). Selecting
         the msvc ABI is the explicit CRT opt-in and links ucrt.lib
         from the SDK; VA still defines the entry symbol and links
         /nodefaultlib so no CRT startup is pulled in. User -l libs
         are passed through as <lib>.lib. *)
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
                              | Target.Gnu | Target.Musl | Target.Abi_none -> [])
                            @ List.map (fun l -> l ^ ".lib") libs))))))

let build ~libs ~(target : Target.t) ~llvm_ir ~output =
  with_temp_file ".ll" (fun input_ll ->
      with_temp_file ".ll" (fun verified_ll ->
          with_temp_file ".o" (fun obj ->
              Result.bind (write_file input_ll llvm_ir) (fun () ->
                  Result.bind
                    (run_command "opt"
                       [ "-passes=verify"; "-S"; input_ll; "-o"; verified_ll ])
                    (fun () ->
                      Result.bind
                        (run_command "llc"
                           [
                             "-filetype=obj";
                             (match target.optimize with
                             | Target.Debug -> "-O0"
                             | Target.Release_safe -> "-O2"
                             | Target.Release_fast -> "-O3"
                             | Target.Release_small -> "-Os");
                             "-o";
                             obj;
                             verified_ll;
                           ])
                        (fun () -> link ~libs target ~obj ~output))))))

let emit_asm ~target ~llvm_ir ~output =
  with_temp_file ".ll" (fun ll ->
      match write_file ll llvm_ir with
      | Error _ as e -> e
      | Ok () -> (
          match run_command "opt" [ "-passes=verify"; ll; "-o"; ll ] with
          | Error _ as e -> e
          | Ok () ->
              run_command "llc"
                [
                  "-mtriple=" ^ Target.triple target;
                  "-filetype=asm";
                  ll;
                  "-o";
                  output;
                ]))
