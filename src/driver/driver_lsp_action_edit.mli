(** Shared edit and action shapes for code actions. *)

type edit = { estart : int; estop : int; enew : string }
(** A byte-offset edit into the document text. *)

val insert : int -> string -> edit
val replace : int -> int -> string -> edit

val action_json :
  uri:string ->
  text:string ->
  title:string ->
  kind:string ->
  ?diagnostic:Va_base.Diagnostic.t ->
  ?preferred:bool ->
  edit list ->
  Driver_lsp_json.json
(** One LSP CodeAction with inline edits. *)

val apply_edits : string -> edit list -> string option
(** The edited text, or [None] when edits overlap. Used to probe a refactor
    against the compiler before offering it. *)

val line_start : string -> int -> int
val line_end : string -> int -> int
val indent_of : string -> int -> string

val delete_lines_span :
  string -> with_leading:bool -> int -> int -> (int * int) option
(** Whole-line deletion span for a declaration, doc and attribute lines above
    included when asked. [None] when the declaration shares its line. *)

val overlaps : int * int -> int -> int -> bool
val slice : string -> int -> int -> string
val is_ident : string -> bool

val typo_candidate : string -> string list -> string option
(** The unique nearest candidate within two edits, or [None]. *)

type context = {
  cache : Driver_lsp_diag.cache;
  roots : string list;
  documents : (string * string) list;
  uri : string;
  target : Va_base.Target.t;
  text : string;
  file : Va_syntax.Ast.file;
}
(** What a quick fix needs: the document, its parsed form, and the analysis
    cache and workspace roots resolution uses. *)

val action :
  context -> string -> Va_base.Diagnostic.t -> edit list -> Driver_lsp_json.json
(** A preferred quickfix action for one diagnostic. *)

val backtick_name : string -> string option
val starts_with : string -> string -> bool
val contains : string -> string -> bool
val expr_at_span : context -> Va_base.Diagnostic.t -> Va_syntax.Ast.expr option

val top_item_at_name :
  context -> Va_base.Diagnostic.t -> Va_syntax.Ast.item option

val delete_item : context -> Va_syntax.Ast.item -> (int * int) option

val all_exprs : Va_syntax.Ast.file -> Va_syntax.Ast.expr list
(** Every expression in a parsed file. *)
