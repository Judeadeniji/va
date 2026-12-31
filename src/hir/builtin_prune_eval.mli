open Va_base

(** Three-valued compile-time condition evaluation for pruning (decision 0079
    D3): target facts alone versus full compile-time knowledge, through aliases
    and single-return helpers. *)

type tri = TTrue | TFalse | TUnknown
type mode = Target_only | Full

type env = {
  aliases : string list;
  consts : (string * Va_syntax.Ast.expr) list;
  helpers : (string * (string list * Va_syntax.Ast.expr)) list;
  in_comptime : bool;
}

val empty_env : env
val builtin_aliases : Va_syntax.Ast.file -> string list
val env_of_file : Va_syntax.Ast.file -> env
val shadow : env -> string list -> env
val pattern_names : Va_syntax.Ast.pattern -> string list
val param_names : Va_syntax.Ast.fn_sig -> string list
val const_of_item : Va_syntax.Ast.item -> (string * Va_syntax.Ast.expr) option

val helper_of_item :
  Va_syntax.Ast.item -> (string * (string list * Va_syntax.Ast.expr)) option

val resolve : env -> int -> Va_syntax.Ast.expr -> Va_syntax.Ast.expr
val builtin_member : env -> int -> Va_syntax.Ast.expr -> string option
val valid_values : string -> string list option
val normalize_literal : Va_syntax.Ast.literal -> string

val scalar :
  Target.t -> env -> mode -> int -> Va_syntax.Ast.expr -> (string * bool) option

val eval_cond : Target.t -> env -> mode -> int -> Va_syntax.Ast.expr -> tri

val eval_condition :
  Target.t -> aliases:string list -> Va_syntax.Ast.expr -> bool option
