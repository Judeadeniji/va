open Va_base

(* Diagnostic formatting and warning policy (D-DIA). *)

(* A module built from several selected files (generic plus target
   variants) is typechecked as one concatenated source. A segment
   records where each file's text sits in that concatenation, so a
   diagnostic span can be mapped back to the file it came from with
   that file's own line and column. *)
type segment = { seg_file : string; seg_source : string; seg_start : int }

let segment_of_span segments (span : Span.t) =
  if span.Span.file_id < 0 then None
  else
    List.fold_left
      (fun acc seg ->
        if seg.seg_start <= span.Span.start_off then Some seg else acc)
      None segments

let line_col source off =
  let off = max 0 (min off (String.length source)) in
  let line = ref 1 and line_start = ref 0 in
  for i = 0 to off - 1 do
    if source.[i] = '\n' then (
      incr line;
      line_start := i + 1)
  done;
  (!line, off - !line_start + 1)

(* Rewrite [d] so its primary span is relative to its own segment.
   Secondary spans in the same segment shift with it; a secondary
   span in a different file becomes a child note naming that file
   and position, because the renderers take one file per diagnostic.
   Returns the diagnostic and the file/source to render it against. *)
let rec remap segments ~file ~source (d : Diagnostic.t) =
  match segment_of_span segments d.Diagnostic.span with
  | None -> (d, file, source)
  | Some seg ->
      let shift (span : Span.t) =
        {
          span with
          Span.start_off = max 0 (span.Span.start_off - seg.seg_start);
          end_off =
            max 0
              (min
                 (String.length seg.seg_source)
                 (span.Span.end_off - seg.seg_start));
        }
      in
      let secondary, extra_children =
        List.fold_left
          (fun (secs, children) (span, label) ->
            match segment_of_span segments span with
            | Some other
              when other.seg_file = seg.seg_file
                   && other.seg_start = seg.seg_start ->
                ((shift span, label) :: secs, children)
            | Some other ->
                let local = max 0 (span.Span.start_off - other.seg_start) in
                let line, col = line_col other.seg_source local in
                ( secs,
                  Diagnostic.note
                    (Printf.sprintf "%s (%s:%d:%d)" label other.seg_file line
                       col)
                  :: children )
            | None -> ((span, label) :: secs, children))
          ([], []) d.Diagnostic.secondary
      in
      let children =
        List.map
          (fun child -> fst3 (remap segments ~file ~source child))
          d.Diagnostic.children
      in
      ( {
          d with
          Diagnostic.span = shift d.Diagnostic.span;
          secondary = List.rev secondary;
          children = children @ List.rev extra_children;
        },
        seg.seg_file,
        seg.seg_source )

and fst3 (a, _, _) = a

let format_diagnostics ?(config : Cli.config option) ?(file = "<input>")
    ?(source = "") ?(segments = []) diags =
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
  let use_color =
    match config with
    | Some { Cli.message_format = `Json; _ } -> false
    | Some c -> Driver_style.enabled c.Cli.color Unix.stderr
    | None -> Driver_style.enabled `Auto Unix.stderr
  in
  let render d =
    let d, file, source = remap segments ~file ~source d in
    match config with
    | Some { Cli.message_format = `Json; _ } ->
        Diagnostic.render_json ~file ~source d
    | _ -> Diagnostic.render_human ~color:use_color ~file ~source d
  in
  let body = String.concat "\n" (List.map render shown) in
  if truncated then
    body ^ "\n"
    ^ Driver_style.error use_color "error:"
    ^ Printf.sprintf
        " aborting due to %d errors; pass --error-limit=0 to show all"
        (List.length errors)
  else body

(* Import resolution reports plain [error[E0202]: ...] strings; the
   span of the quoted path string is known only at the import site.
   Render the message as a diagnostic anchored on that string, so
   the CLI caret and the editor squiggle blame the same token: the
   path, never the binding name it is assigned to. A message that
   already carries a rendered snippet (a dependency's own error,
   formatted where it arose) passes through unchanged. *)
let format_import_error ?config ~file ~source ~segments ~span msg =
  if String.contains msg '\n' then msg
  else
    let prefix = "error[" in
    let code, message =
      if String.starts_with ~prefix msg then
        match String.index_opt msg ']' with
        | Some close when close + 2 < String.length msg ->
            ( String.sub msg 6 (close - 6),
              String.trim
                (String.sub msg (close + 2) (String.length msg - close - 2)) )
        | _ -> ("E0202", msg)
      else ("E0202", msg)
    in
    format_diagnostics ?config ~file ~source ~segments
      [ Diagnostic.error ~code ~span message ]

let warning_name_of_code code =
  Option.map (fun f -> f.Lint_family.fname) (Lint_family.of_code code)

(* Level policy for diagnostics from every pass. Syntax lints
   already arrive leveled by their producer; applying the same
   levels here is idempotent and covers the type-level families
   (deprecated, redundant_cast, unreachable, legacy_method) whose
   producers do not know the package config. A diagnostic that is
   already an error for another reason (E0503 in release modes) is
   never downgraded or dropped. [-Werror] promotes whatever
   warnings remain. *)
let apply_lint_levels (levels : Driver_lint_config.t) diags =
  List.filter_map
    (fun d ->
      match Lint_family.of_code d.Diagnostic.code with
      | None -> Some d
      | Some family -> (
          if d.Diagnostic.severity = Diagnostic.Error && d.code.[0] = 'E' then
            Some d
          else
            match
              Driver_lint_config.level_of levels family.Lint_family.fname
            with
            | Lint_family.Allow -> None
            | Lint_family.Warn ->
                Some { d with Diagnostic.severity = Diagnostic.Warning }
            | Lint_family.Deny | Lint_family.Forbid ->
                Some { d with Diagnostic.severity = Diagnostic.Error }))
    diags

let apply_warning_policy ?levels (config : Cli.config option) diags =
  let warn = match config with Some c -> c.Cli.warn | None -> [] in
  let levels =
    match levels with
    | Some levels -> levels
    | None -> Driver_lint_config.cli_only warn
  in
  let kept = apply_lint_levels levels diags in
  let promoted =
    List.mem "error" warn
    && List.exists (fun d -> d.Diagnostic.severity = Diagnostic.Warning) kept
  in
  (kept, promoted)
