(** In-memory test helpers. No filesystem access and no subprocesses. *)

val default_target : Va_base.Target.t
val windows_target : Va_base.Target.t
val parse_expr_exn : ?target:Va_base.Target.t -> string -> Va_syntax.Ast.expr
val parse_file_exn : ?target:Va_base.Target.t -> string -> Va_syntax.Ast.file
val parse_stmt_exn : ?target:Va_base.Target.t -> string -> Va_syntax.Ast.stmt
val parse_type_exn : ?target:Va_base.Target.t -> string -> Va_syntax.Ast.ty

val parse_errors :
  ?target:Va_base.Target.t -> string -> Va_base.Diagnostic.t list
(** All lexer + parser diagnostics for a file, with recovery; empty when the
    source parses cleanly. *)

val print_expr : string -> unit
(** Parse and print the canonical AST S-expression (snapshot tests). *)

val print_file : string -> unit
val print_type : string -> unit

val print_parse_errors : string -> unit
(** Print one [code: message] line per diagnostic, or [ok]. *)

val hir_of_string : target:Va_base.Target.t -> string -> Va_hir.Hir.module_
val hir_errors : target:Va_base.Target.t -> string -> Va_base.Diagnostic.t list

val print_hir : ?target:Va_base.Target.t -> string -> unit
(** Print typed HIR, or diagnostics when lowering fails. *)

val print_hir_errors : ?target:Va_base.Target.t -> string -> unit

val hir_errors_named :
  ?target:Va_base.Target.t -> name:string -> string -> Va_base.Diagnostic.t list

val print_hir_errors_named :
  ?target:Va_base.Target.t -> name:string -> string -> unit
(** Print [code: message] diagnostics, or [ok]. *)

val mir_of_string : target:Va_base.Target.t -> string -> Va_mir.Mir.module_
val mir_errors : target:Va_base.Target.t -> string -> Va_base.Diagnostic.t list
val llvm_ir_of_string : target:Va_base.Target.t -> string -> string

val print_mir : ?target:Va_base.Target.t -> string -> unit
(** Print canonical MIR (va dump format), or diagnostics. *)

val print_mir_errors : ?target:Va_base.Target.t -> string -> unit
(** Print [code: message] flow/escape diagnostics, or [ok]. *)

val print_mir_unchecked : ?target:Va_base.Target.t -> string -> unit
(** Print MIR without flow/escape checks (debugging, negative tests). *)
