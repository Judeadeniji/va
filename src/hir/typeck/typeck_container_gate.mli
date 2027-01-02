(** Container formation and operation gate for must-consume elements.

    Owning containers ([List], [Map] values, [String], [Bytes]),
    [Mutex]/[RwLock] payloads, and channels admit a must-consume element with a
    receiver-only finisher, including a nested owning container, and teardown
    finishes every remaining element exactly once. Error E0517 rejects the forms
    teardown cannot finish: a handle retained in an optional or error union, an
    unannotated aggregate containing a handle, a handle under a slice, an
    allocator owner, a must-consume map key, any handle in fixed storage, any
    handle payload in [OnceValue]/[Frozen]/[View] (copied out on read), and
    copy-out or payload-place operations on an admitted handle element.

    A type argument that still contains an unresolved type parameter does not
    fire: generic definitions are accepted and the check fires at the concrete
    instantiation, with the span at the user formation or call site. Container
    operations are checked as a backstop for routes that reach a populated
    container without a formation this module saw. *)

val template_is : string -> string -> Typeck_generic_state.template -> bool

val template_in_package : string -> Typeck_generic_state.template -> bool
(** [template_is pkg name template] is true when [template] is the standard
    library definition [name] of package [pkg], identified by canonical defining
    module under any spelling, alias, or re-export. *)

val check_formation :
  Typeck_generic_state.state ->
  Typeck_generic_state.template ->
  Va_syntax.Ast.ty list ->
  Va_base.Span.t ->
  unit
(** Check a type formation at generic instantiation. *)

val check_operation :
  Typeck_generic_state.state ->
  Typeck_generic_state.template ->
  Va_syntax.Ast.ty list ->
  Va_base.Span.t ->
  unit
(** Backstop check for a container or payload operation call. *)

val ast_of_hir_ty : Hir.ty -> Va_syntax.Ast.ty
(** Convert a declaration-registry type to the AST shape the containment
    predicate walks. Only containment structure is preserved; this is not a
    general type conversion. *)

val container_kind :
  Typeck_generic_state.state -> string list -> [ `Owning | `Fixed ] option
(** Owning or fixed collections container named by a written path, resolved
    through aliases and instantiation mangling. *)

val is_annotated_path : Typeck_generic_state.state -> string list -> bool
(** Annotated must-consume type named by a written path. *)
