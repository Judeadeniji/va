(** Expression and block shape checks for the lint families that only need
    syntax: self-comparison, duplicate condition operands, identity operations,
    float equality, discarded pure results, divergence, unnecessary [unsafe],
    and redundant annotations. Conservative: anything needing types beyond a
    simple annotation stays silent. *)

type warn_fn = Driver_lint_scan.warn_fn

val check_binary_lints :
  float_names:string list ->
  int_names:string list ->
  warn_fn ->
  Va_syntax.Ast.expr ->
  unit

val check_discarded : warn_fn -> Va_syntax.Ast.expr -> unit
val block_diverges : Va_syntax.Ast.block -> bool

val unsafe_unnecessary :
  mutable_globals:string list -> Va_syntax.Ast.block -> bool

val ty_simple_name : Va_syntax.Ast.ty -> string option

val redundant_annotation :
  ty_of_name:(string -> string option) ->
  Va_syntax.Ast.ty ->
  Va_syntax.Ast.expr ->
  bool

val check_switch_arms : warn_fn -> Va_syntax.Ast.arm list -> unit

val check_loop_progress :
  warn_fn -> Va_syntax.Ast.expr -> Va_syntax.Ast.block -> unit

val check_dead_stores : warn_fn -> Va_syntax.Ast.block -> unit
