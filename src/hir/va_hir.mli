(** HIR layer facade: builtin pruning, name resolution, typechecking, typed HIR
    and its deterministic printer. *)

module Hir = Hir
module Builtin_prune = Builtin_prune
module Name_res = Name_res
module Typeck = Typeck
module Hir_pp = Hir_pp

val lower_file :
  target:Va_base.Target.t ->
  name:string ->
  Va_syntax.Ast.file ->
  (Hir.module_, Va_base.Diagnostic.t list) result

val lower_module :
  target:Va_base.Target.t ->
  ?name:string ->
  string ->
  (Hir.module_, Va_base.Diagnostic.t list) result
(** Parse, prune Level-2 builtin branches, resolve, typecheck. *)

val lower_expr :
  target:Va_base.Target.t ->
  string ->
  (Hir.expr, Va_base.Diagnostic.t list) result

val lower_parsed_with_imports :
  target:Va_base.Target.t ->
  ?name:string ->
  ?include_tests:bool ->
  imports:(string * string * bool * Hir.module_) list ->
  Va_syntax.Ast.file ->
  (Hir.module_, Va_base.Diagnostic.t list) result
(** [lower_module_with_imports] on an already-parsed file, so the driver can
    time parsing and typechecking separately. *)

val lower_module_with_imports :
  target:Va_base.Target.t ->
  ?name:string ->
  imports:(string * string * bool * Hir.module_) list ->
  string ->
  (Hir.module_, Va_base.Diagnostic.t list) result
(** Like [lower_module] with user modules resolved by the driver: [imports] maps
    [@import] path literals to lowered modules (D-MOD). *)

val members_of_module : Hir.module_ -> Hir.member list
(** Exported members: name, type, visibility, and kind (binding kind,
    initializer, and const value for bindings; declaration for types). *)
