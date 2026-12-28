open Va_base

(* Diagnostic formatting and warning policy (D-DIA). *)

let format_diagnostics ?(config : Cli.config option) ?(file = "<input>")
    ?(source = "") diags =
  let diags =
    List.sort_uniq
      (fun a b ->
        compare
          ( a.Diagnostic.span.Span.start_off,
            a.Diagnostic.code,
            a.Diagnostic.message )
          ( b.Diagnostic.span.Span.start_off,
            b.Diagnostic.code,
            b.Diagnostic.message ))
      diags
  in
  let limit = match config with Some c -> c.Cli.error_limit | None -> 20 in
  (* Warnings do not count toward the error limit (D-DIA-7). *)
  let errors =
    List.filter (fun d -> d.Diagnostic.severity = Diagnostic.Error) diags
  in
  let shown, truncated =
    if limit <= 0 || List.length errors <= limit then (diags, false)
    else
      let kept = ref 0 in
      ( List.filter
          (fun d ->
            if d.Diagnostic.severity <> Diagnostic.Error then true
            else (
              incr kept;
              !kept <= limit))
          diags,
        true )
  in
  let render d =
    match config with
    | Some { Cli.message_format = `Json; _ } ->
        Diagnostic.render_json ~file ~source d
    | _ -> Diagnostic.render_human ~file ~source d
  in
  let body = String.concat "\n" (List.map render shown) in
  let use_color =
    match config with
    | Some { Cli.color = `Always; Cli.message_format = `Human; _ } -> true
    | Some { Cli.color = `Auto; Cli.message_format = `Human; _ } ->
        Sys.getenv_opt "NO_COLOR" = None
        && (Sys.getenv_opt "CLICOLOR_FORCE" <> None || Unix.isatty Unix.stderr)
    | _ -> false
  in
  let body = if use_color then "\027[31m" ^ body ^ "\027[0m" else body in
  if truncated then
    body
    ^ Printf.sprintf
        "\naborting due to %d errors; pass --error-limit=0 to show all"
        (List.length errors)
  else body

let warning_name_of_code = function
  | "W0001" -> Some "unused"
  | "W0503" -> Some "unreachable"
  | "W0002" -> Some "deprecated"
  | _ -> None

let apply_warning_policy (config : Cli.config option) diags =
  let warn = match config with Some c -> c.Cli.warn | None -> [] in
  let disabled name =
    List.mem ("no-" ^ name) warn || List.mem ("Wno-" ^ name) warn
  in
  let kept =
    List.filter
      (fun d ->
        match warning_name_of_code d.Diagnostic.code with
        | Some name -> not (disabled name)
        | None -> true)
      diags
  in
  let promoted =
    List.mem "error" warn
    && List.exists (fun d -> d.Diagnostic.severity = Diagnostic.Warning) kept
  in
  (kept, promoted)

(* Unused declaration warnings (D-DIA-6): parameters, private constants,
   private functions, and imports never referenced in the file.
   #[allow(unused)] on the item suppresses. *)
