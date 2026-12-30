(** Path completion inside a quoted string: [@import("...")] in a [.va] file and
    path-typed values in [va.toml].

    Every item carries the full candidate path as its label and filter text,
    plus a text edit replacing the whole typed text inside the quotes. That
    shape is what makes completion work in a real editor: the client's word
    range stops at [/] and [.], so bare segment labels with no edit range are
    filtered away as soon as a path separator is typed, and a list the client
    filters locally can never drill into a folder. Folder items end in [/] and
    retrigger suggestion on accept, and callers report these lists as incomplete
    so typing re-queries the server instead of filtering the first list forever.
*)

type mode =
  | Import
      (** Import literal: folders drill in, [.va] files complete by stem, other
          files are not modules and stay out. *)
  | Manifest_path
      (** Manifest path value: folders drill in, files keep their full name. *)
  | Manifest_va_file
      (** Manifest entry/bin value: folders drill in, only [.va] files complete.
      *)

val items :
  text:string ->
  replace:int * int ->
  base_dir:string ->
  typed:string ->
  mode:mode ->
  Driver_lsp_json.json list
(** Candidates for the path text [typed] already inside the quotes, resolved
    against [base_dir] (the importing file's directory, or the manifest
    directory). [replace] is the byte range of [typed] in [text]. A typed text
    with a [/] completes inside that folder; [./] and [../] complete relative to
    [base_dir] and its parent. An absolute typed path completes nothing: imports
    and manifest paths are relative. *)

val name_item :
  text:string ->
  replace:int * int ->
  label:string ->
  detail:string ->
  Driver_lsp_json.json
(** A package-name candidate (standard library, dependency, or alias name) with
    the same full-replacement edit shape. *)

val folder_item :
  text:string ->
  replace:int * int ->
  label:string ->
  detail:string ->
  Driver_lsp_json.json
(** A folder drill-in candidate such as [./] or [../], retriggering suggestion
    on accept. *)
