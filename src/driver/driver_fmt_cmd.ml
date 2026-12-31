(* [va fmt [PATH...]]: formatting only, on the shared selection rule.
   Batch mode discovers every input first, continues past parse and
   read failures, writes successes, never writes unparseable source,
   and ends with a summary. Exit codes: 0 clean, 1 parse error or
   [--check] would-change, 2 missing/invalid path or no package. *)
let fmt ~target_of_config ~read_source ~(fail : string -> 'a) config =
  ignore fail;
  let target = target_of_config config in
  let parse_diags source =
    match Va_syntax.Parser.parse_file_recover target source with
    | _, [] -> None
    | _, diags -> Some diags
  in
  let shown_errors = ref 0 in
  let truncated = ref false in
  let report_parse_errors path source diags =
    let limit = config.Cli.error_limit in
    let count = List.length diags in
    if limit > 0 && !shown_errors >= limit then truncated := true
    else
      let diags =
        if limit > 0 && !shown_errors + count > limit then (
          truncated := true;
          List.filteri (fun i _ -> !shown_errors + i < limit) diags)
        else diags
      in
      prerr_endline
        (Driver_diag.format_diagnostics ~config ~file:path ~source diags);
      shown_errors := !shown_errors + count
  in
  match config.Cli.paths with
  | [ "-" ] -> (
      let source = In_channel.input_all In_channel.stdin in
      match parse_diags source with
      | Some diags ->
          report_parse_errors "<stdin>" source diags;
          exit 1
      | None ->
          let formatted = Driver_format.format_source source in
          if config.Cli.check_only then (
            if formatted <> source then (
              prerr_endline
                (Driver_style.warning
                   (Driver_style.enabled config.Cli.color Unix.stderr)
                   "warning:"
                ^ " stdin is not formatted");
              exit 1))
          else print_string formatted)
  | paths when List.mem "-" paths ->
      prerr_endline
        "error: `va fmt -` reads stdin alone; it cannot be mixed with other \
         paths";
      exit 2
  | paths -> (
      match Driver_select.select ~command:"fmt" ~paths with
      | Error msg ->
          prerr_endline msg;
          exit 2
      | Ok selection ->
          List.iter prerr_endline selection.Driver_select.errors;
          let formatted = ref 0 in
          let unchanged = ref 0 in
          let would_change = ref [] in
          let parse_errors = ref 0 in
          let read_errors = ref 0 in
          List.iter
            (fun path ->
              if Filename.basename path = "va.toml" then (
                prerr_endline
                  ("error: " ^ path
                 ^ " is not a VA source file. Pass a .va file, a directory, or \
                    no path to use the current package");
                incr read_errors)
              else
                match read_source path with
                | Error _ ->
                    prerr_endline (Driver_select.missing_message path);
                    incr read_errors
                | Ok source -> (
                    match parse_diags source with
                    | Some diags ->
                        incr parse_errors;
                        report_parse_errors path source diags
                    | None ->
                        let out = Driver_format.format_source source in
                        if out = source then incr unchanged
                        else if config.Cli.check_only then
                          would_change := path :: !would_change
                        else (
                          Out_channel.with_open_bin path (fun oc ->
                              Out_channel.output_string oc out);
                          incr formatted)))
            selection.files;
          let would_change = List.rev !would_change in
          List.iter
            (fun path ->
              prerr_endline
                (Driver_style.warning
                   (Driver_style.enabled config.Cli.color Unix.stderr)
                   "warning:"
                ^ " " ^ path ^ " is not formatted"))
            would_change;
          let batch = selection.batch in
          if batch && not config.Cli.quiet then (
            List.iter
              (fun path ->
                prerr_endline ("note: skipped symlinked directory " ^ path))
              selection.skipped_symlinks;
            let first =
              if config.Cli.check_only then
                Printf.sprintf "%d would change" (List.length would_change)
              else Printf.sprintf "%d formatted" !formatted
            in
            Printf.eprintf
              "fmt: %s, %d unchanged, %d parse errors, %d read errors%s\n" first
              !unchanged !parse_errors !read_errors
              (if !truncated then
                 "; diagnostics truncated by --error-limit (pass \
                  --error-limit=0 to show all)"
               else ""));
          if selection.errors <> [] || !read_errors > 0 then exit 2
          else if !parse_errors > 0 || would_change <> [] then exit 1)
