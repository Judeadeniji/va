(** Rename and reference targets and occurrence search for the language server,
    plus the organize-imports code action. *)

open Driver_lsp_decls

type target_info = {
  word : string;
  word_span : int * int;
  decl : decl option;
  definition_only : bool;
      (** This occurrence resolves for definition and hover but must not be
          renamed from, such as an import string. *)
}

val target_at :
  ?roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  int ->
  target_info option
(** The identifier at a byte offset and the declaration it resolves to. *)

type replacement =
  | Plain
  | Field_shorthand
      (** Record shorthand ([Point { x }]) when the field is renamed: the edit
          expands it to [Point { new: x }]. *)
  | Binding_shorthand
      (** Record or pattern shorthand when the local or binding is renamed: the
          edit expands it to [Point { x: new }]. *)

type occurrence = {
  ouri : string;
  otext : string;
  ospan : int * int;
  oreplacement : replacement;
}

val replacement_text : replacement -> old:string -> new_name:string -> string
(** The edit text for one occurrence under a rename. *)

val occurrences_of :
  ?roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  target_info ->
  occurrence list
(** Verified occurrences of the target declaration across the workspace,
    including files that are not open: the defining file, importers under
    whatever alias they chose, files that reach the name through a re-export,
    record literal and pattern field names, named arguments, and named format
    placeholders. A token counts only when scope analysis or the definition
    resolver attributes it to this exact declaration, so shadowed bindings and
    same-named members of other types never match, and strings and comments
    never match except for format placeholders. Sorted by path, then span. *)

val locations_json :
  include_declaration:bool ->
  target_info ->
  occurrence list ->
  Driver_lsp_json.json
(** LSP Location array for occurrences, dropping the declaration itself when
    [include_declaration] is false. *)

val workspace_edit_json :
  target_info -> new_name:string -> occurrence list -> Driver_lsp_json.json
(** LSP WorkspaceEdit renaming every occurrence, expanding record shorthand
    where an occurrence requires it. *)

val renameable : target_info -> bool
(** False for unresolved names, compiler-provided members, and standard library
    declarations. *)

val organize_imports : string -> string -> Driver_lsp_json.json list
(** Code actions that sort and dedupe each contiguous block of import binding
    lines. Empty when every block is already organized. *)
