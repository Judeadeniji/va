open Va_base

open Va_hir
(** Facade for the [va.mir] library: HIR lowering, flow and escape checks, and
    deterministic MIR printing. Pure; no I/O. *)

module Mir = Mir
module Lower_hir = Lower_hir
module Flow_check = Flow_check
module Escape_check = Escape_check
module Mir_pp = Mir_pp
module Mir_specialize = Mir_specialize
module Mir_tail = Mir_tail
module Mir_checked_loop = Mir_checked_loop

val lower_fn : target:Target.t -> Hir.item -> Mir.fn

val lower_module :
  target:Target.t -> Hir.module_ -> (Mir.module_, Diagnostic.t list) result

val lower_module_with_warnings :
  target:Target.t ->
  Hir.module_ ->
  (Mir.module_ * Diagnostic.t list, Diagnostic.t list) result
