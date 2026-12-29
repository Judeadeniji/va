(** Completion contexts that need the recovered AST: switch cases, named
    arguments, record literal and pattern fields, and type positions. *)

val case_items :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_json.json list option
(** [Some items] when the cursor is where a switch arm goes: after [case], or on
    an empty line inside a switch whose scrutinee is an enum. Items are the
    variants no arm covers yet, as qualified patterns ([case Color.Green]), plus
    [else] when no catch-all arm exists. VA patterns do not parse shorthand
    ([case .Green] is a parse error), so the qualified form is what gets
    inserted, over any shorthand dot already typed. *)

val field_items :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_json.json list
(** Named argument names, payload constructor fields, and record literal or
    pattern field names not already written, when the cursor is at the start of
    an argument or field. Empty elsewhere. *)

val in_type_position : Va_base.Target.t -> string -> int -> bool
(** The cursor is writing a type: a binding annotation, a parameter or return
    type, or a struct field type. *)
