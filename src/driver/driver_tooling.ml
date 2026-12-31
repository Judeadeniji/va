open Va_base

(* Tooling commands: doc, package scaffold, machine fixes (D-TOO-1/8/9). *)

let read_source path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let fail config msg = Driver_style.fail_with config.Cli.color msg
let target_of_config = Driver_target.target_of_config

let doc config =
  if List.mem "-" config.Cli.paths then (
    prerr_endline
      "error: `va doc -` does not read stdin; stdin source belongs to `va fmt \
       -` and `va check - --stdin-path <PATH>`";
    exit 2);
  match Driver_select.select ~command:"doc" ~paths:config.Cli.paths with
  | Error msg ->
      prerr_endline msg;
      exit 2
  | Ok selection ->
      List.iter prerr_endline selection.Driver_select.errors;
      let target = target_of_config config in
      let esc s =
        String.concat ""
          (List.map
             (function
               | '<' -> "&lt;"
               | '>' -> "&gt;"
               | '&' -> "&amp;"
               | '"' -> "\\\""
               | '\\' -> "\\\\"
               | c -> String.make 1 c)
             (List.init (String.length s) (String.get s)))
      in
      let parse_errors = ref 0 in
      let per_file =
        List.filter_map
          (fun path ->
            match read_source path with
            | Error _ ->
                prerr_endline (Driver_select.missing_message path);
                incr parse_errors;
                None
            | Ok source ->
                let file, diags =
                  Va_syntax.Parser.parse_file_recover target source
                in
                if diags <> [] then (
                  incr parse_errors;
                  prerr_endline
                    (Driver_diag.format_diagnostics ~config ~file:path ~source
                       diags);
                  None)
                else
                  let items =
                    List.filter_map
                      (fun (item : Va_syntax.Ast.item) ->
                        let name, kind =
                          match item.idesc with
                          | Va_syntax.Ast.Item_fn f -> (f.fname.name, "fn")
                          | Va_syntax.Ast.Item_struct st ->
                              (st.sname.name, "struct")
                          | Va_syntax.Ast.Item_enum e -> (e.ename.name, "enum")
                          | Va_syntax.Ast.Item_type_alias a ->
                              (a.tname.name, "type")
                          | Va_syntax.Ast.Item_binding b -> (
                              match b.bpattern.pat_desc with
                              | Va_syntax.Ast.Pat_name id -> (id.name, "binding")
                              | _ -> ("", "binding"))
                          | Va_syntax.Ast.Item_test _
                          | Va_syntax.Ast.Item_comptime _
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
                  Some (path, items))
          selection.files
      in
      (match config.Cli.message_format with
      | `Json ->
          let batch = selection.batch in
          print_endline
            ("["
            ^ String.concat ","
                (List.concat_map
                   (fun (path, items) ->
                     List.map
                       (fun (name, kind, docs) ->
                         if batch then
                           Printf.sprintf
                             "{\"file\":\"%s\",\"name\":\"%s\",\"kind\":\"%s\",\"doc\":\"%s\"}"
                             (esc path) (esc name) kind (esc docs)
                         else
                           Printf.sprintf
                             "{\"name\":\"%s\",\"kind\":\"%s\",\"doc\":\"%s\"}"
                             (esc name) kind (esc docs))
                       items)
                   per_file)
            ^ "]")
      | `Human ->
          print_endline "<!DOCTYPE html><html><body>";
          List.iter
            (fun (path, items) ->
              if selection.batch then Printf.printf "<h1>%s</h1>\n" (esc path);
              List.iter
                (fun (name, kind, docs) ->
                  Printf.printf "<h2>%s %s</h2><p>%s</p>\n" kind (esc name)
                    (esc docs))
                items)
            per_file;
          print_endline "</body></html>");
      if selection.errors <> [] then exit 2
      else if !parse_errors > 0 then exit 1

(* Apply every non-overlapping mechanical fix. Overlapping fixes
   (a cast inside a cast) apply the outermost first; the inner one
   is reported again on the re-lint after fixing, and a second
   [--fix] run takes it. *)
let apply_fixes source diags =
  let fixes =
    List.filter_map
      (fun (d : Diagnostic.t) ->
        match d.fix with
        | None -> None
        | Some fix ->
            let replacement =
              match (fix.fix_text, fix.fix_from_span) with
              | Some text, _ -> Some text
              | None, Some span
                when span.Span.start_off >= 0
                     && span.Span.end_off <= String.length source
                     && span.Span.start_off <= span.Span.end_off ->
                  Some
                    (String.sub source span.Span.start_off
                       (span.Span.end_off - span.Span.start_off))
              | None, _ -> None
            in
            Option.map (fun text -> (fix, text)) replacement)
      diags
    |> List.sort (fun (a, _) (b, _) ->
        compare
          ( a.Diagnostic.fix_span.Span.start_off,
            -(a.Diagnostic.fix_span.Span.end_off
            - a.Diagnostic.fix_span.Span.start_off) )
          ( b.Diagnostic.fix_span.Span.start_off,
            -(b.Diagnostic.fix_span.Span.end_off
            - b.Diagnostic.fix_span.Span.start_off) ))
  in
  let buf = Buffer.create (String.length source) in
  let pos = ref 0 and applied = ref 0 in
  List.iter
    (fun (fix, text) ->
      let start = fix.Diagnostic.fix_span.Span.start_off in
      let stop = fix.Diagnostic.fix_span.Span.end_off in
      if start >= !pos && stop >= start && stop <= String.length source then (
        Buffer.add_substring buf source !pos (start - !pos);
        Buffer.add_string buf text;
        pos := stop;
        incr applied))
    fixes;
  Buffer.add_substring buf source !pos (String.length source - !pos);
  (Buffer.contents buf, !applied)

(* [va check --fix] legacy method conversion: [pub(package) fn arena_reset(self:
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
                  when f.fowner = None
                       && f.fvis = Va_syntax.Ast.Private
                       && String.starts_with ~prefix:"pub(package)"
                            (String.sub source item.ispan.Span.start_off
                               (min 12
                                  (String.length source
                                 - item.ispan.Span.start_off))) -> (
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
          (* Old generic spelling: [List(T).push(T: type, ...)] becomes
             [List(T: type).push(...)]. The parameter moves into the
             head; it is never merely deleted, which would turn the
             method into a specialization on a type named [T].
             Method-introduced parameters stay. A head name that
             cannot be paired with exactly one parameter is refused
             with a reason and left alone. *)
          let module Ast = Va_syntax.Ast in
          let rec bare_names (ty : Ast.ty) : Ast.ident list =
            match ty.tdesc with
            | Ast.Ty_name [ id ] -> [ id ]
            | Ast.Ty_applied (_, args) -> List.concat_map bare_names args
            | Ast.Ty_pointer t | Ast.Ty_optional t | Ast.Ty_many_pointer t ->
                bare_names t
            | Ast.Ty_slice (_, t) -> bare_names t
            | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.concat_map bare_names ts
            | _ -> []
          in
          let delete_param (param : Ast.param) =
            let start = param.pspan.Span.start_off in
            let stop = param.pspan.Span.end_off in
            let rec skip_spaces i =
              if i < String.length source && source.[i] = ' ' then
                skip_spaces (i + 1)
              else i
            in
            let after = skip_spaces stop in
            if after < String.length source && source.[after] = ',' then
              (start, skip_spaces (after + 1), "")
            else
              let rec back i =
                if i > 0 && source.[i - 1] = ' ' then back (i - 1) else i
              in
              let before = back start in
              if before > 0 && source.[before - 1] = ',' then
                (before - 1, stop, "")
              else (start, stop, "")
          in
          let old_spelling_edits =
            List.concat_map
              (fun (item : Ast.item) ->
                match item.idesc with
                | Ast.Item_fn f -> (
                    match f.fowner with
                    | Some
                        ({ Ast.tdesc = Ast.Ty_applied (_, args); _ } as owner)
                      ->
                        let binders = Ast.binder_names f.fowner_binders in
                        let binder_spans =
                          List.map
                            (fun (id : Ast.ident) -> id.nspan)
                            f.fowner_binders
                        in
                        let head_bare =
                          List.filter
                            (fun (id : Ast.ident) ->
                              not (List.mem id.nspan binder_spans))
                            (List.concat_map bare_names args)
                        in
                        let type_params =
                          List.filter_map
                            (fun (param : Ast.param) ->
                              match (param.pdesc, param.pty) with
                              | Ast.Param_name id, Some ty
                                when match ty.tdesc with
                                     | Ast.Ty_name [ t ] -> t.name = "type"
                                     | _ -> false ->
                                  Some (id.name, param)
                              | _ -> None)
                            f.fsig.params
                        in
                        let old_names =
                          List.filter
                            (fun (name, _) ->
                              (not (List.mem name binders))
                              && List.exists
                                   (fun (id : Ast.ident) -> id.name = name)
                                   head_bare)
                            type_params
                        in
                        let ambiguous =
                          List.exists
                            (fun (name, _) ->
                              List.length
                                (List.filter
                                   (fun (id : Ast.ident) -> id.name = name)
                                   head_bare)
                              <> 1
                              || List.length
                                   (List.filter
                                      (fun (n, _) -> n = name)
                                      type_params)
                                 <> 1)
                            old_names
                        in
                        if ambiguous then (
                          if not config.Cli.quiet then
                            Printf.eprintf
                              "va check --fix: cannot migrate `%s.%s`: a \
                               head                                argument \
                               and a type parameter cannot \
                               be                                paired \
                               unambiguously; move the \
                               parameter                                into \
                               the head by hand\n"
                              (Option.value
                                 (Ast.owner_base_name (Some owner))
                                 ~default:"_")
                              f.fname.name;
                          [])
                        else
                          List.concat_map
                            (fun (name, param) ->
                              let head_id =
                                List.find
                                  (fun (id : Ast.ident) -> id.name = name)
                                  head_bare
                              in
                              [
                                ( head_id.nspan.Span.end_off,
                                  head_id.nspan.Span.end_off,
                                  ": type" );
                                delete_param param;
                              ])
                            old_names
                    | _ -> [])
                | _ -> [])
              file.fitems
          in
          let edits = edits @ old_spelling_edits in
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
