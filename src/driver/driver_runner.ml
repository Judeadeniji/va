open Va_base

(* Test/bench runner: each case runs in its own process. *)

let run_cases ~validate_sanitize ~target_of_config ~entry_path ~read_source
    ~fail ~compile_source ~default_output ~run_program config ~bench =
  validate_sanitize config;
  let target = target_of_config config in
  let path =
    entry_path config
      ~command:(if bench then "bench" else "test")
      ~allow_lib:true
  in
  match read_source path with
  | Error msg -> fail config msg
  | Ok source ->
      (* Cases may live in implementation modules the entry imports
         relatively (a package entry gathering src/ modules). Follow
         relative imports inside the entry's directory tree so
         [va test] on the entry runs the package's cases. *)
      let sources =
        let seen = ref [] in
        let rec visit file src =
          (* The same implementation module reached through different
             relative spellings ([./src/list] from the entry,
             [./list] from a sibling) is one file; canonicalize so
             its cases run once. *)
          let file =
            try Unix.realpath file with Unix.Unix_error _ -> file
          in
          if List.mem file !seen then []
          else (
            seen := file :: !seen;
            let dir = Filename.dirname file in
            let imports =
              String.split_on_char '\n' src
              |> List.filter_map (fun line ->
                  let line = String.trim line in
                  match String.split_on_char '"' line with
                  | _ :: lit :: _
                    when String.starts_with ~prefix:"./" lit
                         || String.starts_with ~prefix:"../" lit ->
                      let target = Filename.concat dir (lit ^ ".va") in
                      if Sys.file_exists target then Some target else None
                  | _ -> None)
            in
            (file, src)
            :: List.concat_map
                 (fun target ->
                   match read_source target with
                   | Ok s -> visit target s
                   | Error _ -> [])
                 imports)
        in
        visit path source
      in
      let items =
        List.concat_map
          (fun (file, src) ->
            List.map
              (fun (kind, name, tags) -> (file, src, kind, name, tags))
              (Driver_cases_parse.test_items src))
          sources
        |> List.filter (fun (_, _, kind, name, tags) ->
            (kind = if bench then "bench" else "test")
            &&
            match config.Cli.filter with
            | None -> true
            | Some f ->
                let rec contains i =
                  i + String.length f <= String.length name
                  && (String.sub name i (String.length f) = f
                     || contains (i + 1))
                in
                contains 0 || List.mem f tags)
      in
      let color_out = Driver_style.enabled config.Cli.color Unix.stdout in
      let json = config.Cli.message_format = `Json in
      let json_event name status duration_ms =
        Printf.printf
          "{\"name\":\"%s\",\"status\":\"%s\",\"duration_ms\":%.3f}\n" name
          status duration_ms
      in
      if items = [] then (
        if json then Printf.printf "{\"passed\":0,\"failed\":0}\n"
        else
          Printf.printf "%s\n"
            (Driver_style.dim color_out
               (Printf.sprintf "0 %s" (if bench then "benches" else "tests")));
        exit 0);
      let failures = ref 0 in
      List.iter
        (fun (file, src, _, name, _) ->
          let renamed = Driver_cases_parse.rename_tests src in
          let all_items = Driver_cases_parse.test_items src in
          let idx =
            let rec find i = function
              | [] -> 0
              | (_, n, _) :: rest ->
                  if n = name then i + 1 else find (i + 1) rest
            in
            find 0 all_items
          in
          let main_src =
            if bench then
              Printf.sprintf
                "\n\
                 fn main(): i32 {\n\
                \    var i: i32 = 0\n\
                \    while i < 1000 {\n\
                \        __va_case_%d()\n\
                \        i = i + 1\n\
                \    }\n\
                \    return 0\n\
                 }\n"
                idx
            else
              Printf.sprintf
                "\nfn main(): i32 { __va_case_%d()\n    return 0\n}\n" idx
          in
          match compile_source ~config ~file ~target (renamed ^ main_src) with
          | Error msg ->
              incr failures;
              Printf.printf "%s %s (compile)\n%s\n"
                (Driver_style.error color_out "FAIL")
                name msg
          | Ok (ir, link_libs) -> (
              let output = default_output ~target ~file in
              match
                Llvm_toolchain.build ~on_phase:None ~libs:link_libs ~target
                  ~llvm_ir:ir ~output
              with
              | Error msg ->
                  incr failures;
                  Printf.printf "%s %s (link) %s\n"
                    (Driver_style.error color_out "FAIL")
                    name msg
              | Ok () ->
                  let started = Unix.gettimeofday () in
                  let code = run_program output in
                  let elapsed = Unix.gettimeofday () -. started in
                  if code = 0 then
                    if bench then
                      Printf.printf "%s %s: %.3f ms/iter (1000 iters)\n"
                        (Driver_style.accent color_out "bench")
                        name
                        (elapsed *. 1000.0 /. 1000.0)
                    else if json then
                      json_event name "passed" (elapsed *. 1000.0)
                    else
                      Printf.printf "%s %s\n"
                        (Driver_style.success color_out "ok")
                        name
                  else (
                    incr failures;
                    Printf.printf "%s %s (exit %d)\n"
                      (Driver_style.error color_out "FAIL")
                      name code)))
        items;
      if json then
        Printf.printf "{\"passed\":%d,\"failed\":%d}\n"
          (List.length items - !failures)
          !failures
      else
        Printf.printf "%s\n"
          (Driver_style.bold color_out
             (Printf.sprintf "%d passed, %d failed"
                (List.length items - !failures)
                !failures));
      if !failures > 0 then exit 1
