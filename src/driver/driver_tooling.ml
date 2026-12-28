open Va_base

(* Tooling commands: doc, lint, package scaffold (D-TOO-1/8/9). *)

let read_source path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let fail msg =
  if
    String.starts_with ~prefix:"error" msg || String.starts_with ~prefix:"{" msg
  then prerr_endline msg
  else prerr_endline ("error: " ^ msg);
  exit 1

let target_of_config (config : Cli.config) =
  let base =
    match config.target with Some target -> target | None -> Target.default
  in
  { base with mode = config.mode; freestanding = config.freestanding }

let doc config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va doc requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source -> (
          let target = target_of_config config in
          let file, _ = Va_syntax.Parser.parse_file_recover target source in
          let esc s =
            String.concat ""
              (List.map
                 (function
                   | '<' -> "&lt;"
                   | '>' -> "&gt;"
                   | '&' -> "&amp;"
                   | '"' -> "\\\""
                   | c -> String.make 1 c)
                 (List.init (String.length s) (String.get s)))
          in
          let items =
            List.filter_map
              (fun (item : Va_syntax.Ast.item) ->
                let name, kind =
                  match item.idesc with
                  | Va_syntax.Ast.Item_fn f -> (f.fname.name, "fn")
                  | Va_syntax.Ast.Item_struct st -> (st.sname.name, "struct")
                  | Va_syntax.Ast.Item_enum e -> (e.ename.name, "enum")
                  | Va_syntax.Ast.Item_type_alias a -> (a.tname.name, "type")
                  | Va_syntax.Ast.Item_binding b -> (
                      match b.bpattern.pat_desc with
                      | Va_syntax.Ast.Pat_name id -> (id.name, "binding")
                      | _ -> ("", "binding"))
                  | Va_syntax.Ast.Item_test _ | Va_syntax.Ast.Item_comptime _
                  | Va_syntax.Ast.Item_invalid ->
                      ("", "")
                in
                if name = "" then None
                else
                  let docs =
                    String.concat "\n"
                      (List.map
                         (fun (d : Va_syntax.Ast.doc) -> d.dtext)
                         item.idocs)
                  in
                  Some (name, kind, docs))
              file.fitems
          in
          match config.Cli.message_format with
          | `Json ->
              print_endline
                ("["
                ^ String.concat ","
                    (List.map
                       (fun (name, kind, docs) ->
                         Printf.sprintf
                           "{\"name\":\"%s\",\"kind\":\"%s\",\"doc\":\"%s\"}"
                           (esc name) kind (esc docs))
                       items)
                ^ "]")
          | `Human ->
              print_endline "<!DOCTYPE html><html><body>";
              List.iter
                (fun (name, kind, docs) ->
                  Printf.printf "<h2>%s %s</h2><p>%s</p>\n" kind (esc name)
                    (esc docs))
                items;
              print_endline "</body></html>"))

let lint_source path source =
  (* L0001 unused binding: name bound but never referenced again. *)
  let lines = String.split_on_char '\n' source in
  let warnings = ref [] in
  List.iteri
    (fun i line ->
      let trimmed = String.trim line in
      let binding_name =
        let prefixes = [ "var "; "const "; "comptime const " ] in
        List.find_map
          (fun prefix ->
            let idx =
              let n = String.length prefix and h = String.length trimmed in
              let rec go i =
                if i + n > h then None
                else if String.sub trimmed i n = prefix then Some i
                else go (i + 1)
              in
              go 0
            in
            match idx with
            | Some idx ->
                let rest =
                  String.sub trimmed
                    (idx + String.length prefix)
                    (String.length trimmed - idx - String.length prefix)
                in
                let name =
                  String.split_on_char ' ' rest
                  |> List.hd |> String.split_on_char ':' |> List.hd
                  |> String.split_on_char '=' |> List.hd |> String.trim
                in
                if name = "" || String.starts_with ~prefix:"_" name then None
                else Some name
            | None -> None)
          prefixes
      in
      match binding_name with
      | Some name ->
          let uses =
            List.fold_left
              (fun acc l ->
                if
                  String.split_on_char ' ' l
                  |> List.exists (fun w ->
                      String.trim w = name
                      || String.starts_with ~prefix:(name ^ ".") (String.trim w)
                      || String.starts_with ~prefix:(name ^ "(") (String.trim w)
                      || String.starts_with ~prefix:(name ^ "[") (String.trim w))
                then acc + 1
                else acc)
              0 lines
          in
          if uses <= 1 then
            warnings :=
              Printf.sprintf "%s:%d: warning[L0001]: unused variable `%s`" path
                (i + 1) name
              :: !warnings
      | None -> ())
    lines;
  List.rev !warnings

let lint config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va lint requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source ->
          let warnings = lint_source path source in
          List.iter print_endline warnings;
          if warnings <> [] && config.Cli.check_only then exit 1)

let new_package config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va new requires a package NAME";
      exit 2
  | Some name ->
      if not (Driver_package.valid_package_name name) then
        fail ("error: invalid package name `" ^ name ^ "`");
      if Sys.file_exists name then fail ("error: " ^ name ^ " already exists");
      Unix.mkdir name 0o755;
      Unix.mkdir (Filename.concat name "src") 0o755;
      Out_channel.with_open_bin (Filename.concat name "va.toml") (fun oc ->
          Printf.fprintf oc
            "name = \"%s\"\n\
             version = \"0.1.0\"\n\
             edition = \"2026\"\n\n\
             [dependencies]\n"
            name);
      Out_channel.with_open_bin
        (Filename.concat (Filename.concat name "src") "main.va")
        (fun oc -> Out_channel.output_string oc "fn main(): i32 { 0 }\n");
      Printf.printf "created package %s\n" name
