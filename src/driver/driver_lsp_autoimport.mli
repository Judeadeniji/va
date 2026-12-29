(** Auto-import completion items.

    Public members of standard library packages and workspace modules the
    document has not imported yet, offered by their plain name. Choosing one
    inserts the qualified name ([collections.list_init]) and adds the import
    binding ([const collections = @import("collections")]) after the document's
    existing imports, or at the top when there are none. A module already
    imported under another alias is offered in qualified form under that alias
    instead, never imported twice. When the natural alias is taken by an
    unrelated declaration, the binding uses a [_pkg] suffix so the inserted code
    still compiles. *)

val items :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Driver_lsp_json.json list

val import_insertion : string -> string -> string -> int * string
(** [import_insertion text alias literal] is the (line, binding text) a new
    import binding for [literal] under [alias] would be inserted as. *)

type candidate = {
  cmember : string;
  cqualified : string;
  cliteral : string;
  calias : string;
  cimport : (int * string) option;
}

val candidates_for_name :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  string ->
  candidate list
(** Modules exporting exactly this member name, for the missing-import quick
    fix. Same alias rules as completion items. *)
