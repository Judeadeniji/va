let resolve choice ~isatty ~env =
  match choice with
  | `Always -> true
  | `Never -> false
  | `Auto -> (
      let no_color =
        match env "NO_COLOR" with Some value -> value <> "" | None -> false
      in
      let forced =
        match env "CLICOLOR_FORCE" with
        | Some value -> value <> "" && value <> "0"
        | None -> false
      in
      if no_color then false
      else if forced then true
      else if env "CLICOLOR" = Some "0" then false
      else
        match env "TERM" with
        | None | Some "" | Some "dumb" -> false
        | Some _ -> isatty)

let enabled choice fd =
  resolve choice ~isatty:(Unix.isatty fd) ~env:Sys.getenv_opt

let paint on code text =
  if on then "\027[" ^ code ^ "m" ^ text ^ "\027[0m" else text

let bold on text = paint on "1" text
let dim on text = paint on "2" text
let error on text = paint on "1;31" text
let warning on text = paint on "1;33" text
let success on text = paint on "1;32" text
let accent on text = paint on "1;36" text

let fail_with choice msg =
  let on = enabled choice Unix.stderr in
  let already =
    String.starts_with ~prefix:"error[" msg
    || String.starts_with ~prefix:"warning[" msg
    || String.starts_with ~prefix:"\027[" msg
    || String.starts_with ~prefix:"{" msg
  in
  if already then prerr_endline msg
  else if String.starts_with ~prefix:"error: " msg then
    prerr_endline (error on "error:" ^ String.sub msg 6 (String.length msg - 6))
  else prerr_endline (error on "error:" ^ " " ^ msg);
  exit 1
