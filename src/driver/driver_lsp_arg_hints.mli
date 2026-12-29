(** Parameter-name inlay hints for call arguments, from the callee type the
    typechecker resolved. *)

val argument_hints_of_calls :
  (Va_hir.Hir.call_kind * Va_hir.Hir.expr * Va_hir.Hir.arg list) list ->
  (int * int * string) list
(** [(start byte offset, end byte offset, label)] for each argument whose
    parameter name is worth showing: [name:] for a fixed parameter, [...xs:] on
    the first argument collected by a rest parameter, and [xs:] on a spread
    argument. Named arguments, method receivers, later rest elements, and
    arguments that already spell the parameter name (except that first rest
    element) get no hint. A bare extern [...] and a pattern rest parameter have
    no name to show. *)
