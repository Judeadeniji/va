open Va_base

open Va_syntax
(** Facade for the [va.hir] library: lowering, [builtin] pruning, name
    resolution, typechecking, and printing. Pure; no I/O. *)

module Hir = Hir
module Builtin_prune = Builtin_prune
module Name_res = Name_res
module Typeck = Typeck
module Hir_pp = Hir_pp

val lower_expr :
  target:Target.t -> Ast.expr -> (Hir.expr, Diagnostic.t list) result

val lower_item :
  target:Target.t -> Ast.item -> (Hir.item, Diagnostic.t list) result

val lower_module :
  target:Target.t ->
  ?name:string ->
  string ->
  (Hir.module_, Diagnostic.t list) result
