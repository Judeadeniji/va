module Ast = Va_syntax.Ast

val last_name : Ast.ident list -> string
val ty_equal : Ast.ty -> Ast.ty -> bool
val subst_ty : (string * Ast.ty) list -> Ast.ty -> Ast.ty
val subst_sig : (string * Ast.ty) list -> Ast.fn_sig -> Ast.fn_sig

val match_pattern :
  binders:string list ->
  rigid:string list ->
  Ast.ty ->
  Ast.ty ->
  (string * Ast.ty) list option

val patterns_overlap :
  binders_a:string list -> Ast.ty -> binders_b:string list -> Ast.ty -> bool

val subsumes :
  binders_general:string list ->
  Ast.ty ->
  binders_specific:string list ->
  Ast.ty ->
  bool

type specificity = Equal | More_specific | Less_specific | Incomparable

val specificity :
  binders_a:string list ->
  Ast.ty ->
  binders_b:string list ->
  Ast.ty ->
  specificity

val signature_difference :
  general_sig:Ast.fn_sig ->
  general_unsafe:bool ->
  general_vis:Ast.visibility ->
  subst:(string * Ast.ty) list ->
  spec_sig:Ast.fn_sig ->
  spec_unsafe:bool ->
  spec_vis:Ast.visibility ->
  string option

val specificity_score : string list -> Ast.ty -> int
