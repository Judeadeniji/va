(* Formatter v1: normalize indentation by brace depth, trim trailing
   whitespace, single final newline. Lines inside fenced strings are
   left untouched. *)
(* Formatter (D-TOO-1): parse-validated, trivia-aware line formatter.
   Brace depth and spacing normalization consider only code segments:
   braces/spaces inside strings, char literals, and comments are never
   touched, and fenced-string content lines are preserved verbatim. *)
let fmt ~target_of_config ~read_source ~(fail : string -> 'a) config =
  let format_one path source =
    let target = target_of_config config in
    match Va_syntax.Parser.parse_file_recover target source with
    | _, (_ :: _ as diags) ->
        ignore
          (fail
             (Driver_diag.format_diagnostics ~config ~file:path ~source diags));
        ""
    | _, [] -> Driver_format.format_source source
  in
  match config.Cli.source with
  | None ->
      prerr_endline
        "error: va fmt needs a file, a directory, or `-` to read from stdin";
      exit 2
  | Some "-" ->
      let source = In_channel.input_all In_channel.stdin in
      let formatted = format_one "<stdin>" source in
      if config.Cli.dry_run then (
        if formatted <> source then
          prerr_endline "would format stdin (dry run, nothing written)")
      else if config.Cli.check_only then (
        if formatted <> source then (
          prerr_endline
            (Driver_style.warning
               (Driver_style.enabled config.Cli.color Unix.stderr)
               "warning:"
            ^ " stdin is not formatted");
          exit 1))
      else print_string formatted
  | Some path when Sys.is_directory path ->
      let rec collect dir =
        Sys.readdir dir |> Array.to_list |> List.sort String.compare
        |> List.concat_map (fun name ->
            let child = Filename.concat dir name in
            if Sys.is_directory child then collect child
            else if Filename.check_suffix child ".va" then [ child ]
            else [])
      in
      let unformatted = ref [] in
      List.iter
        (fun file ->
          match read_source file with
          | Error msg -> ignore (fail msg)
          | Ok source ->
              let formatted = format_one file source in
              if config.Cli.check_only || config.Cli.dry_run then (
                if formatted <> source then unformatted := file :: !unformatted)
              else if formatted <> source then
                Out_channel.with_open_bin file (fun oc ->
                    Out_channel.output_string oc formatted))
        (collect path);
      if !unformatted <> [] && config.Cli.dry_run then
        List.iter
          (fun file -> prerr_endline ("would format " ^ file ^ " (dry run)"))
          (List.rev !unformatted)
      else if !unformatted <> [] then (
        List.iter
          (fun file ->
            prerr_endline
              (Driver_style.warning
                 (Driver_style.enabled config.Cli.color Unix.stderr)
                 "warning:"
              ^ " " ^ file ^ " is not formatted"))
          (List.rev !unformatted);
        exit 1)
  | Some path -> (
      match read_source path with
      | Error msg -> ignore (fail msg)
      | Ok source ->
          let formatted = format_one path source in
          if config.Cli.dry_run then (
            if formatted <> source then
              prerr_endline ("would format " ^ path ^ " (dry run)"))
          else if config.Cli.check_only then (
            if formatted <> source then (
              prerr_endline
                (Driver_style.warning
                   (Driver_style.enabled config.Cli.color Unix.stderr)
                   "warning:"
                ^ " " ^ path ^ " is not formatted");
              exit 1))
          else
            Out_channel.with_open_bin path (fun oc ->
                Out_channel.output_string oc formatted))
