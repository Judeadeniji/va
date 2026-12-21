(** In-memory test helpers. No filesystem access and no subprocesses. *)

val default_target : Va_base.Target.t

val parse_expr_exn :
  ?target:Va_base.Target.t -> string -> Va_syntax.Ast.expr

val parse_file_exn :
  ?target:Va_base.Target.t -> string -> Va_syntax.Ast.file

val hir_of_string :
  target:Va_base.Target.t -> string -> Va_hir.Hir.module_

val mir_of_string :
  target:Va_base.Target.t -> string -> Va_mir.Mir.module_

val mir_errors :
  target:Va_base.Target.t -> string -> Va_base.Diagnostic.t list

val llvm_ir_of_string :
  target:Va_base.Target.t -> string -> string
