open Driver_lsp_json

type mode = Import | Manifest_path | Manifest_va_file

(* CompletionItemKind: Folder = 19, File = 17, Module = 9. *)

let make_item ~text ~replace ~label ~kind ~detail ~folder =
  let start, stop = replace in
  JObj
    ([
       ("label", JStr label);
       ("kind", JNum (float_of_int kind));
       ("detail", JStr detail);
       ("filterText", JStr label);
       ("sortText", JStr ((if folder then "0" else "1") ^ label));
       ( "textEdit",
         JObj
           [
             ("range", Driver_lsp_pos.range_json text start stop);
             ("newText", JStr label);
           ] );
     ]
    @
    if folder then
      [
        ( "command",
          JObj
            [
              ("title", JStr "Complete path");
              ("command", JStr "editor.action.triggerSuggest");
            ] );
      ]
    else [])

let name_item ~text ~replace ~label ~detail =
  make_item ~text ~replace ~label ~kind:9 ~detail ~folder:false

let folder_item ~text ~replace ~label ~detail =
  make_item ~text ~replace ~label ~kind:19 ~detail ~folder:true

let split_typed typed =
  match String.rindex_opt typed '/' with
  | None -> ("", typed)
  | Some i ->
      ( String.sub typed 0 (i + 1),
        String.sub typed (i + 1) (String.length typed - i - 1) )

let items ~text ~replace ~base_dir ~typed ~mode =
  if String.starts_with ~prefix:"/" typed then []
  else
    let dir_part, segment = split_typed typed in
    let list_dir =
      if dir_part = "" then base_dir else Filename.concat base_dir dir_part
    in
    match Sys.readdir list_dir with
    | exception Sys_error _ -> []
    | names ->
        names |> Array.to_list |> List.sort compare
        |> List.filter_map (fun name ->
            (* Hidden entries stay out unless the user typed the
               dot that asks for them. *)
            if
              String.starts_with ~prefix:"." name
              && not (String.starts_with ~prefix:"." segment)
            then None
            else
              let full = Filename.concat list_dir name in
              let is_dir =
                try Sys.is_directory full with Sys_error _ -> false
              in
              if is_dir then
                let package =
                  Sys.file_exists (Filename.concat full "va.toml")
                in
                Some
                  (make_item ~text ~replace
                     ~label:(dir_part ^ name ^ "/")
                     ~kind:19
                     ~detail:(if package then "package folder" else "folder")
                     ~folder:true)
              else
                let va_file = Filename.check_suffix name ".va" in
                match mode with
                | Import when va_file ->
                    Some
                      (make_item ~text ~replace
                         ~label:(dir_part ^ Filename.chop_suffix name ".va")
                         ~kind:17 ~detail:"module" ~folder:false)
                | Import -> None
                | Manifest_va_file when not va_file -> None
                | Manifest_path | Manifest_va_file ->
                    Some
                      (make_item ~text ~replace ~label:(dir_part ^ name)
                         ~kind:17 ~detail:"file" ~folder:false))
