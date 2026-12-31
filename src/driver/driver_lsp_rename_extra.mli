(** Rename surfaces the declaration search does not cover: [va.toml] [[alias]]
    keys and their [@import] sites, and module file renames reported by the
    client through [workspace/willRenameFiles]. *)

type alias_target = {
  aname : string;
  akey_span : int * int;
  aplaceholder_span : int * int;
      (** Span prepareRename highlights: the key in [va.toml], or the alias head
          inside the import string the rename started from. *)
  amanifest_uri : string;
  amanifest_text : string;
}

val valid_new_name : string -> bool
(** A rename target the parser would accept as an identifier: identifier
    characters, not a keyword, not the bare discard [_]. *)

val alias_at :
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  int ->
  alias_target option
(** The [[alias]] declaration at a cursor: on the key in [va.toml], or on the
    alias head of an [@import("alias")] / [@import("alias/sub")] string in a
    [.va] file of the package that declares it. [None] elsewhere, including
    relative import strings, which file rename covers instead. *)

val alias_edit :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  alias_target ->
  new_name:string ->
  Driver_lsp_json.json option
(** WorkspaceEdit renaming the alias key, chained alias targets naming it, and
    the head of every import literal in the declaring package (open or not).
    Files of a nested package keep their own alias of the same name. [None] when
    [new_name] is invalid, a standard library name, or already declared as an
    alias or dependency in the same manifest. *)

val will_rename_files :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  Driver_lsp_json.json ->
  Driver_lsp_json.json
(** [workspace/willRenameFiles] params to a WorkspaceEdit that keeps imports
    working after a [.va] file moves: relative import literals resolving to the
    old path are respelled from each importing file, [[alias]] targets and
    [entry]/[bin] values naming it are respelled from their manifest, and import
    literals through an alias or dependency name are left alone because the
    declaration edit covers them. The client performs the rename itself. *)

val prepare :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  is_va:bool ->
  string ->
  string ->
  int ->
  Driver_lsp_json.json
(** [textDocument/prepareRename] result for a manifest or VA document: an
    [[alias]] target first, then the declaration search when [is_va]. [JNull]
    when nothing at the cursor renames. *)

val rename :
  roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  is_va:bool ->
  string ->
  string ->
  int ->
  new_name:string ->
  Driver_lsp_json.json
(** [textDocument/rename] result, same dispatch as {!prepare}. An invalid
    [new_name] is refused with [JNull] before anything is searched. *)
