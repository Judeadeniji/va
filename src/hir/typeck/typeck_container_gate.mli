(** Rejection of must-consume element types in containers that cannot preserve
    the obligation to finish each handle exactly once.

    The check runs at generic instantiation: forming [collections.List(T)],
    [collections.Map(K, V)], [collections.Entry(K, V)], or a sync payload type
    ([Mutex]/[RwLock]/[OnceValue]/[Frozen]/[View]) with a type argument that
    contains a must-consume handle at any depth is error E0517. Channel
    formations ([Channel], [UnboundedChannel], [Sender], [Receiver],
    [SendError]) are rejected only when the element contains [fs.File] or
    [process.Child], because a queued file or child would be discarded without
    being finished, while the other handles are finished when a queued value is
    dropped.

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
