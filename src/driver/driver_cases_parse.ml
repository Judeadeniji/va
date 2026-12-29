let trim_left s =
  let rec go i =
    if i < String.length s && (s.[i] = ' ' || s.[i] = '\t') then go (i + 1)
    else String.sub s i (String.length s - i)
  in
  go 0

let case_of_line line =
  let t = trim_left line in
  let parse kind =
    let prefix = kind ^ " \"" in
    if String.starts_with ~prefix t then
      match String.index_from_opt t (String.length prefix) '"' with
      | Some stop ->
          Some
            ( kind,
              String.sub t (String.length prefix) (stop - String.length prefix)
            )
      | None -> None
    else None
  in
  match parse "test" with Some _ as r -> r | None -> parse "bench"

let tag_of_line line =
  let t = trim_left line in
  let prefix = "#[tag(\"" in
  if String.starts_with ~prefix t then
    match String.index_from_opt t (String.length prefix) '"' with
    | Some stop ->
        Some (String.sub t (String.length prefix) (stop - String.length prefix))
    | None -> None
  else None

(* Each case carries the #[tag("...")] labels written directly above it;
   --filter matches the case name or any of its tags. *)
let test_items source =
  let pending = ref [] in
  String.split_on_char '\n' source
  |> List.filter_map (fun line ->
      match tag_of_line line with
      | Some tag ->
          pending := tag :: !pending;
          None
      | None -> (
          match case_of_line line with
          | Some (kind, name) ->
              let tags = List.rev !pending in
              pending := [];
              Some (kind, name, tags)
          | None ->
              if trim_left line <> "" then pending := [];
              None))

let rename_tests source =
  let counter = ref 0 in
  String.split_on_char '\n' source
  |> List.map (fun line ->
      match case_of_line line with
      | Some _ ->
          incr counter;
          Printf.sprintf "fn __va_case_%d(): void {" !counter
      | None when tag_of_line line <> None -> ""
      | None ->
          let t = trim_left line in
          if
            String.starts_with ~prefix:"fn main(" t
            || String.starts_with ~prefix:"fn main (" t
          then "fn __va_user_main" ^ String.sub t 7 (String.length t - 7)
          else line)
  |> String.concat "\n"
