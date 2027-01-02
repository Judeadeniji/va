open Va_hir

val path_join : string -> string -> string
val path_ancestor : string -> string -> bool

(* The must-consume leaf places of a type, by dot path. An
   annotated or hardcoded handle with no must-consume fields is
   its own leaf; an aggregate (annotated or not) whose fields
   carry the obligation has those fields as leaves. *)
val mc_leaves :
  (Hir.ty -> bool) ->
  Mir.type_decl list ->
  string list list ->
  string ->
  Hir.ty ->
  string list
