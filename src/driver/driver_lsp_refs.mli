(** Rename and reference targets and occurrence search for the language server,
    plus the organize-imports code action. *)

open Driver_lsp_decls

type target_info = {
  word : string;
  word_span : int * int;
  decl : decl option;
  local_bounds : (int * int) option;
  definition_only : bool;
      (** This occurrence resolves for definition and hover but must not be
          renamed from. *)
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

val occurrences_of :
  ?roots:string list ->
  documents:(string * string) list ->
  target:Va_base.Target.t ->
  string ->
  string ->
  target_info ->
  (string * string * (int * int)) list
(** Occurrences as (uri, document text, byte span): the defining file in bare
    form plus qualified [alias.name] uses in open documents that import it.
    Locals stay inside their enclosing item. Strings and comments never count.
*)

val renameable : target_info -> bool
(** False for unresolved names, compiler-provided members, and standard library
    declarations. *)

val organize_imports : string -> string -> Driver_lsp_json.json list
(** Code actions that sort and dedupe each contiguous block of import binding
    lines. Empty when every block is already organized. *)
