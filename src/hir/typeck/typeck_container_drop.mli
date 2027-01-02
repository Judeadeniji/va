(** Whether container teardown can finish an element type exactly once: handle
    recognition at any depth, and the undroppable forms (retained optional or
    error union, unannotated aggregate, slice, allocator owner, join result
    holding a handle, and annotated types with no receiver-only finisher). *)

type handle = { display : string; file_child : bool; noun : string }
type rejection = { rhandle : handle; rreason : string }

val contains_unresolved : Typeck_generic_state.state -> Va_syntax.Ast.ty -> bool

val find_handle :
  Typeck_generic_state.state -> bool -> Va_syntax.Ast.ty -> handle option

val find_undroppable :
  Typeck_generic_state.state -> Va_syntax.Ast.ty -> rejection option
