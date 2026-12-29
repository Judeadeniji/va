(** Lowering for hosted [fmt.print] family calls: the template is a string
    literal (checked in HIR), so each literal chunk and each placeholder becomes
    one runtime write. The result is [void | IoError] from the accumulated write
    status. *)

val lower_fmt :
  Lower_hir_builder.ops ->
  Lower_hir_builder.state ->
  Va_hir.Hir.expr ->
  Va_hir.Hir.expr ->
  Va_hir.Hir.arg list ->
  Mir.value

val lower_writer_method :
  Lower_hir_builder.ops ->
  Lower_hir_builder.state ->
  Va_hir.Hir.expr ->
  fd:int ->
  method_name:string ->
  Va_hir.Hir.arg list ->
  Mir.value option
(** [io.stdout.write(data)] / [flush()] for a known fd (1 stdout, 2 stderr, -1
    sink). *)
