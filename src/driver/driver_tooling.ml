open Va_base

(* Tooling commands: doc, lint, package scaffold (D-TOO-1/8/9). *)

let read_source path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let fail config msg = Driver_style.fail_with config.Cli.color msg
let target_of_config = Driver_target.target_of_config

let doc config =
  match config.Cli.source with
  | None ->
      prerr_endline
        "error: va doc needs a SOURCE file, for example `va doc main.va`";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail config msg
      | Ok source -> (
          let target = target_of_config config in
          let file, diags = Va_syntax.Parser.parse_file_recover target source in
          if diags <> [] then
            fail config
              (Driver_diag.format_diagnostics ~config ~file:path ~source diags);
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
      prerr_endline
        "error: va lint needs a SOURCE file, for example `va lint main.va`";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail config msg
      | Ok source ->
          let warnings = lint_source path source in
          if config.Cli.message_format = `Json then
            List.iter
              (fun warning ->
                Printf.printf "{\"warning\":\"%s\"}\n"
                  (String.concat "\\\"" (String.split_on_char '"' warning)))
              warnings
          else
            let on = Driver_style.enabled config.Cli.color Unix.stdout in
            List.iter
              (fun warning ->
                (* Style the severity word inside the lint line. *)
                let styled =
                  match String.index_opt warning '[' with
                  | Some i when i >= 7 ->
                      String.sub warning 0 (i - 7)
                      ^ Driver_style.warning on "warning"
                      ^ String.sub warning i (String.length warning - i)
                  | _ -> warning
                in
                print_endline styled)
              warnings;
            if warnings <> [] && config.Cli.check_only then exit 1)

(* Package template layout: the convention entry [main.va] sits beside
   [va.toml] (no [entry] key needed), and [src/] holds the package's
   other code as flat modules. There is no [src/main.va] or
   [src/lib.va] default. [va init] preserves an entry beside the
   manifest as it is; a directory whose only entry sits under [src/]
   gets that file named explicitly in the manifest instead of a
   second entry beside [va.toml]. *)
let template_manifest ?entry_line name =
  Printf.sprintf
    "name = \"%s\"\n\
     version = \"0.1.0\"\n\
     edition = \"2026\"\n\
     %s\n\
     [dependencies]\n"
    name
    (match entry_line with Some line -> line ^ "\n" | None -> "")

let template_main =
  "fn main(): i32 {\n    const answer = 42\n    return answer - 42\n}\n"

let write_new_file path text =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)

let existing_entry root =
  List.find_opt
    (fun rel ->
      let path = Filename.concat root rel in
      Sys.file_exists path && not (Sys.is_directory path))
    [ "main.va"; "lib.va"; "index.va" ]

let new_package config =
  match config.Cli.source with
  | None ->
      prerr_endline
        "error: va new needs a package NAME, for example `va new myapp`";
      exit 2
  | Some name ->
      if not (Driver_package.valid_package_name name) then
        fail config ("invalid package name `" ^ name ^ "`");
      if Sys.file_exists name then fail config (name ^ " already exists");
      Unix.mkdir name 0o755;
      Unix.mkdir (Filename.concat name "src") 0o755;
      write_new_file (Filename.concat name "va.toml") (template_manifest name);
      write_new_file (Filename.concat name "main.va") template_main;
      let on = Driver_style.enabled config.Cli.color Unix.stdout in
      Printf.printf "%s %s\n"
        (Driver_style.success on "created package")
        (Driver_style.bold on name);
      if not config.Cli.quiet then
        Printf.printf "%s\n"
          (Driver_style.dim on ("next: cd " ^ name ^ " && va run"))

let init_package config =
  let name =
    match config.Cli.source with
    | Some name -> name
    | None -> Filename.basename (Sys.getcwd ())
  in
  if not (Driver_package.valid_package_name name) then
    fail config
      ("invalid package name `" ^ name
     ^ "`: use lowercase letters, digits, `-`, or `_`, starting with a letter");
  if Sys.file_exists "va.toml" then
    fail config "va.toml already exists in this directory";
  if Sys.file_exists "src" && not (Sys.is_directory "src") then
    fail config
      "src already exists and is not a directory, so va init cannot create the \
       flat src/ code directory. Rename that file, then run va init again";
  let src_entry =
    match existing_entry "." with
    | Some _ -> None
    | None ->
        if Sys.file_exists "src/main.va" then Some "bin = \"src/main.va\""
        else if Sys.file_exists "src/lib.va" then Some "entry = \"src/lib.va\""
        else None
  in
  write_new_file "va.toml" (template_manifest ?entry_line:src_entry name);
  if not (Sys.file_exists "src") then Unix.mkdir "src" 0o755;
  (* Preserve an existing entry exactly as it is; only a directory with
     no entry at all gets the convention [main.va] beside [va.toml]. *)
  (match (existing_entry ".", src_entry) with
  | Some _, _ | None, Some _ -> ()
  | None, None -> write_new_file "main.va" template_main);
  let on = Driver_style.enabled config.Cli.color Unix.stdout in
  Printf.printf "%s %s\n"
    (Driver_style.success on "initialized package")
    (Driver_style.bold on name);
  if not config.Cli.quiet then
    Printf.printf "%s\n" (Driver_style.dim on "next: va run")

(* [va fix] legacy method conversion: [pub(package) fn arena_reset(self:
   *Arena)] becomes [pub fn Arena.reset(self: *Arena)] only when the
   name is exactly the snake_case owner prefix plus the method name.
   Ambiguous helpers ([reset_all]) are left for manual conversion. *)
let fix_methods config =
  match config.Cli.source with
  | None -> ()
  | Some path -> (
      match read_source path with
      | Error _ -> ()
      | Ok source ->
          let target = target_of_config config in
          let file, _ = Va_syntax.Parser.parse_file_recover target source in
          let snake s =
            let buf = Buffer.create (String.length s + 4) in
            String.iteri
              (fun i c ->
                if c >= 'A' && c <= 'Z' then (
                  if i > 0 then Buffer.add_char buf '_';
                  Buffer.add_char buf (Char.lowercase_ascii c))
                else Buffer.add_char buf c)
              s;
            Buffer.contents buf
          in
          let edits =
            List.filter_map
              (fun (item : Va_syntax.Ast.item) ->
                match item.idesc with
                | Va_syntax.Ast.Item_fn f
                  when f.fowner = None && f.fvis = Va_syntax.Ast.Pub_package
                  -> (
                    let self_ty =
                      List.find_map
                        (fun (param : Va_syntax.Ast.param) ->
                          match (param.pdesc, param.pty) with
                          | Va_syntax.Ast.Param_name id, Some ty
                            when id.name = "self" ->
                              Some ty
                          | _ -> None)
                        f.fsig.params
                    in
                    match self_ty with
                    | Some ty -> (
                        let rec base (ty : Va_syntax.Ast.ty) =
                          match ty.tdesc with
                          | Va_syntax.Ast.Ty_pointer inner
                          | Va_syntax.Ast.Ty_many_pointer inner ->
                              base inner
                          | Va_syntax.Ast.Ty_name path
                          | Va_syntax.Ast.Ty_applied (path, _) -> (
                              match List.rev path with
                              | last :: _ -> Some (last.name, ty)
                              | [] -> None)
                          | _ -> None
                        in
                        match base ty with
                        | Some (owner, owner_ty) ->
                            let prefix = snake owner ^ "_" in
                            if String.starts_with ~prefix f.fname.name then
                              let method_name =
                                String.sub f.fname.name (String.length prefix)
                                  (String.length f.fname.name
                                 - String.length prefix)
                              in
                              let owner_src =
                                String.sub source owner_ty.tspan.Span.start_off
                                  (owner_ty.tspan.Span.end_off
                                 - owner_ty.tspan.Span.start_off)
                              in
                              Some
                                ( item.ispan.Span.start_off,
                                  f.fname.nspan.Span.end_off,
                                  "pub fn " ^ owner_src ^ "." ^ method_name )
                            else None
                        | None -> None)
                    | None -> None)
                | _ -> None)
              file.fitems
          in
          if edits <> [] && not config.Cli.dry_run then
            let edits =
              List.sort (fun (a, _, _) (b, _, _) -> compare b a) edits
            in
            let out =
              List.fold_left
                (fun src (start, finish, replacement) ->
                  String.sub src 0 start ^ replacement
                  ^ String.sub src finish (String.length src - finish))
                source edits
            in
            Out_channel.with_open_bin path (fun oc ->
                Out_channel.output_string oc out))
