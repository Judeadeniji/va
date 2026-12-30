(** Type inference for completion contexts the syntactic resolver cannot type on
    its own: inferred receivers after a dot, and the expected enum type of a dot
    shorthand.

    Receiver types come first from the syntactic resolver (annotations, record
    literals, calls with a known return type). When that cannot type the
    receiver, the file is re-analyzed through the diagnostics cache with the
    incomplete member access removed or the statement completed, and the
    receiver expression's HIR type decides. Nothing is guessed: a receiver whose
    type neither route knows, and optional or error-union receivers (VA rejects
    member access on both), yield no members. *)

type members =
  | Decls of Driver_lsp_decls.decl list * (string * string) list
      (** Member declarations plus type-argument substitutions to apply to their
          details, for example [[("T", "i32")]] for a [collections.List(i32)]
          receiver. *)
  | Builtin_len of string
      (** The one builtin member, [len: usize], of a [str], slice, or array
          receiver. Carries the rendered receiver type. *)
  | Record_fields of (string * string) list
      (** Fields of an anonymous record type, as (name, rendered type). *)
  | Tuple_indices of (string * string) list
      (** Tuple elements, as (index label, rendered type): [pair.] offers [0]
          and [1] with their member types. *)

val receiver_members :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  receiver_start:int ->
  receiver_end:int ->
  partial_end:int ->
  chain:string list option ->
  members option
(** Members of the receiver expression spanning [receiver_start] to
    [receiver_end], where the text from [receiver_end] to [partial_end] is the
    dot and any partial member name the user has typed. [chain] is the dotted
    name chain when the receiver is one. *)

val substitute : (string * string) list -> string -> string
(** Replace whole-word type variables in a rendered signature. *)

val expected_enums_at :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_decls.decl list
(** The enum or error-enum declarations a dot shorthand at the offset is
    expected to belong to, from a binding annotation, a return type, an
    assignment target, a call argument's parameter type, a record field type, a
    list element type, or the other side of a comparison. An error union
    contributes its error enum. Empty when the context names no enum type. *)

val expected_types_at :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  int ->
  Driver_lsp_decls.decl list
(** The type declarations a dot shorthand at the offset is expected to belong
    to, from a binding annotation, a return type, an assignment target, a call
    argument's parameter type, a record field type, a list element type, or the
    other side of a comparison. An error union contributes its error enum. Empty
    when the context names no type. *)

val scrutinee_enums :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Va_syntax.Ast.expr ->
  Driver_lsp_decls.decl list
(** Enum declarations a switch scrutinee expression can hold, for case
    completion. Covers annotated and inferred bindings, fields, calls, and error
    unions. *)

val visible_enums :
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  Driver_lsp_decls.decl list
(** Every enum declared in the document or exported by an imported module. *)
