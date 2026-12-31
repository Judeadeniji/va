val int_literal : Va_syntax.Ast.expr -> int option
val constant_condition : Va_syntax.Ast.expr -> bool option
val null_test : Va_syntax.Ast.expr -> (string * bool) option
val block_text : Va_syntax.Ast.block -> string
val expr_reads : Va_syntax.Ast.expr -> string list
val block_has_call : Va_syntax.Ast.block -> bool
val block_writes : Va_syntax.Ast.block -> string list
val block_has_exit : Va_syntax.Ast.block -> bool
val range_interval : Va_syntax.Ast.pattern -> (int * int) option
val expr_has_call : Va_syntax.Ast.expr -> bool
val capture_names : Va_syntax.Ast.literal -> string list
val bool_literal : Va_syntax.Ast.expr -> bool option

type warn_fn =
  ?fix:Va_base.Diagnostic.fix -> string -> Va_base.Span.t -> string -> unit

val declare_pattern :
  (Va_syntax.Ast.ident -> unit) -> Va_syntax.Ast.pattern -> unit

val walk_ty :
  (string -> unit) -> (Va_syntax.Ast.expr -> unit) -> Va_syntax.Ast.ty -> unit

val walk_sig :
  (string -> unit) ->
  (Va_syntax.Ast.expr -> unit) ->
  Va_syntax.Ast.fn_sig ->
  unit

val check_condition :
  warn_fn -> (string * bool) list -> string -> Va_syntax.Ast.expr -> unit
