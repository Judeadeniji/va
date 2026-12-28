(** Typechecker facade: ties the mutually recursive checker record and exposes
    granular lowering entry points. *)

module Typeck_state = Typeck_state
module Typeck_types = Typeck_types
module Typeck_stdlib = Typeck_stdlib
module Typeck_expr_common = Typeck_expr_common
module Typeck_name = Typeck_name
module Typeck_ops = Typeck_ops
module Typeck_control = Typeck_control
module Typeck_fmt = Typeck_fmt
module Typeck_expr = Typeck_expr
module Typeck_call = Typeck_call
module Typeck_stmt = Typeck_stmt
module Typeck_item = Typeck_item
module Typeck_comptime = Typeck_comptime

val checker : Typeck_state.checker

val lower_file :
  target:Va_base.Target.t ->
  name:string ->
  ?user_modules:(string * (string * Hir.ty * Hir.visibility) list) list ->
  ?imported_structs:(string * Hir.field list) list ->
  ?imported_enums:(string * bool * Hir.variant list * Hir.visibility) list ->
  ?imported_aliases:(string * Hir.ty * Hir.visibility) list ->
  Va_syntax.Ast.file ->
  (Hir.module_, Va_base.Diagnostic.t list) result
(** Prune builtin branches, resolve names, typecheck, produce typed HIR. *)

val lower_expr :
  target:Va_base.Target.t ->
  Va_syntax.Ast.expr ->
  (Hir.expr, Va_base.Diagnostic.t list) result

val check_format_string : string -> (unit, Va_base.Diagnostic.t list) result
(** Validate a template with no arguments (arity errors surface). *)
