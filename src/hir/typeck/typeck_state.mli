open Va_base

(** Shared typechecker context: target, declaration registries, diagnostic
    accumulation, and the mutually-recursive checker record tied together by the
    [Typeck] facade. The diagnostic buffer is local to one lowering run,
    threaded explicitly in [ctx]; there is no global state. *)

type decls = {
  structs : (string * Hir.field list * Hir.visibility) list;
  enums : (string * bool * Hir.variant list * Hir.visibility) list;
  aliases : (string * Va_syntax.Ast.ty) list;
}

type ctx = {
  target : Target.t;
  builtin_aliases : string list;
  diags : Diagnostic.t list ref;
  decls : decls;
  unsafe_depth : int;
  ret_ty : Hir.ty option;
  in_defer : bool;
  in_comptime : bool;
  loops : (string option * Hir.ty option ref) list;
  narrowing : (string * Hir.ty * bool ref) list;
  user_modules : (string * (string * Hir.ty * Hir.visibility) list) list;
  comptime_consts : (string * Typeck_comptime.value) list;
  comptime_fns : Typeck_comptime.fn_decl list;
  comptime_params : (string * string list) list;
  inferred_rets : (string * Hir.ty) list;
  imported_structs : (string * Hir.field list) list;
}

type checker = {
  expr :
    ctx ->
    Name_res.env ->
    expected:Hir.ty option ->
    Va_syntax.Ast.expr ->
    Hir.expr;
  block :
    ctx ->
    Name_res.env ->
    expected:Hir.ty option ->
    Va_syntax.Ast.block ->
    Hir.block;
  stmt :
    ctx -> Name_res.env -> Va_syntax.Ast.stmt -> Name_res.env * Hir.stmt list;
  pattern :
    ctx ->
    Name_res.env ->
    Hir.ty ->
    bool ->
    Va_syntax.Ast.pattern ->
    Name_res.env * Hir.pattern;
  item : ctx -> Name_res.env -> Va_syntax.Ast.item -> Hir.item;
}

val make_ctx :
  target:Target.t ->
  builtin_aliases:string list ->
  ?user_modules:(string * (string * Hir.ty * Hir.visibility) list) list ->
  decls ->
  ctx

val error : ctx -> string -> Span.t -> string -> unit
val invalidate_narrowing : ctx -> string -> unit
val narrowing_ty : ctx -> string -> Hir.ty option
val mutated_names : Va_syntax.Ast.block -> string list
val diagnostics : ctx -> Diagnostic.t list
val has_errors : ctx -> bool
