(** Module lowering: declaration collection, type function monomorphization,
    module const evaluation, item checking. *)

val lower_file :
  Typeck_state.checker ->
  target:Va_base.Target.t ->
  name:string ->
  ?user_modules:(string * string * bool * Hir.member list) list ->
  ?include_tests:bool ->
  ?imported_must_consume:Hir.must_consume_decl list ->
  Va_syntax.Ast.file ->
  (Hir.module_, Va_base.Diagnostic.t list) result
