(** Imported declaration types for generic expansion receiver inference: return
    types of imported plain functions and associated constructors, and field
    types of imported structs, so a binding inferred from [fs.read_file(...)?]
    or [collections.Bytes.init(alloc)] still instantiates generic methods. *)

val ast_of_hir_ty : canonicals:string list -> Hir.ty -> Va_syntax.Ast.ty
(** Convert a HIR type back to written form. A mangled instantiation segment
    ([List$<module hash>$u8]) becomes the applied type [collections.List(u8)]
    with the defining module as qualifier. *)

val lookup_fn_ret :
  Typeck_generic_state.state -> string list -> Va_syntax.Ast.ty option
(** Declared return type of the imported function named by a written path, such
    as [["fs"; "read_file"]] or [["collections"; "Bytes"; "init"]]. Ambiguous
    matches give [None]. *)

val lookup_field_ty :
  Typeck_generic_state.state ->
  Va_syntax.Ast.ty ->
  string ->
  Va_syntax.Ast.ty option
(** Declared type of a field of an imported struct. *)
