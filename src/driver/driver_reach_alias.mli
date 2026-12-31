(** Import-alias use analysis for reachability planning. *)

val alias_use : string -> Va_syntax.Ast.item list -> bool * string list
(** Member names referenced through the alias in the given items, and whether
    the module value itself escapes (demand everything). *)
