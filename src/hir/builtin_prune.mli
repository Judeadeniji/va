open Va_base

(** Level-2 [builtin] constant folding and dead-branch pruning (D-STD-10).

    Runs on the untyped AST before name resolution and typechecking: any
    [if]/[switch] whose condition is a compile-time [builtin] constant is
    replaced by its taken branch, so untaken branches may reference platform
    symbols that do not exist on this target. All branches were already
    syntax-parsed. Item-level [comptime if] declarations are spliced into the
    file. *)

val builtin_aliases : Va_syntax.Ast.file -> string list
(** Names bound to [@import("builtin")] at module level. *)

val eval_condition :
  Target.t -> aliases:string list -> Va_syntax.Ast.expr -> bool option
(** [Some b] when the expression is a builtin constant condition:
    [builtin.os == .linux], [builtin.ptr_bits == 64], [builtin.os.is_unix()],
    combined with [!], [&&], [||]. *)

val prune_expr :
  Target.t -> aliases:string list -> Va_syntax.Ast.expr -> Va_syntax.Ast.expr

val prune_item :
  Target.t ->
  aliases:string list ->
  Va_syntax.Ast.item ->
  Va_syntax.Ast.item list
(** One item, or the spliced declarations of a taken [comptime if]. *)

val prune_file : Target.t -> Va_syntax.Ast.file -> Va_syntax.Ast.file
