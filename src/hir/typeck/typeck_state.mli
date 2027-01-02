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

type local_reexport = {
  lr_name : string;
  lr_module : string;
  lr_target : string;
  lr_member : Hir.member;
}

type narrowing_fact =
  string * Hir.ty option * Hir.ty option * Span.t * string list * string list
(** (place, then-type, else-type, binding span, then-excluded variants,
    else-excluded variants) *)

type ctx = {
  target : Target.t;
  builtin_aliases : string list;
  diags : Diagnostic.t list ref;
  decls : decls;
  unsafe_depth : int;
  thread_scope_depth : int;
  callback_place : bool;
  current_item : string;
  callback_params : string list;
  ret_ty : Hir.ty option;
  returns : (Hir.ty * Va_base.Span.t) list ref;
  in_defer : bool;
  in_comptime : bool;
  loops : (string option * Hir.ty option ref) list;
  narrowing : (string * Hir.ty * bool ref * Span.t) list;
  excluded_variants : (string * string * bool ref * Span.t) list;
      (** Enum/bool variants flow has ruled out for a place, so a later switch
          need not cover them again. *)
  aliases : (string * string * Span.t * Span.t) list ref;
  user_modules : (string * Hir.member list) list;
  module_ids : (string * string) list;
  same_package_modules : string list;
  comptime_consts : (string * Typeck_comptime.value) list;
  comptime_fns : Typeck_comptime.fn_decl list;
  comptime_params : (string * string list) list;
  inferred_rets : (string * Hir.ty) list;
  imported_structs : (string * Hir.field list) list;
  imported_enums : (string * bool * Hir.variant list * Hir.visibility) list;
  imported_aliases : (string * Hir.ty * Hir.visibility) list;
  import_aliases : (string * string) list;
  in_fn_body : bool;
  current_comptime_params : string list;
  include_tests : bool;
  deprecated : (string * string) list;
  allowed_warnings : string list;
  direct_builtin_call : bool;
  receiver_addr_span : Va_base.Span.t option;
  receiver_deref_span : Va_base.Span.t option;
  local_methods : (string * bool * Va_syntax.Ast.visibility) list;
  local_comptime : string list;
  struct_layouts : (string * Hir.layout) list;
  comptime_failed : string list;
  const_widths : (string * string) list;
  module_name : string;
  synchronized_types : string list list;
  must_consume_decls : Hir.must_consume_decl list;
  local_reexports : local_reexport list;
  namespace_aliases : (string * string) list;
  guards : (string * int * Hir.ty) list;
  guard_aliases : (string * Span.t * narrowing_fact list * bool ref) list;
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
  ?user_modules:(string * Hir.member list) list ->
  decls ->
  ctx

val warn :
  ctx ->
  ?fix:Va_base.Diagnostic.fix ->
  string ->
  Va_base.Span.t ->
  string ->
  unit

val lint_error :
  ctx ->
  ?fix:Va_base.Diagnostic.fix ->
  string ->
  Va_base.Span.t ->
  string ->
  unit
(** An enforced lint: error severity in the warning channel, so levels and
    [#[allow]] still apply before the driver fails the build. *)

val error : ctx -> string -> Span.t -> string -> unit
val validate_rest_params : ctx -> Va_syntax.Ast.param list -> unit
val check_import_shadow : ctx -> string -> Va_base.Span.t -> unit
val invalidate_narrowing_name : ctx -> string -> unit
val invalidate_narrowing : ctx -> Name_res.env -> string -> unit
val invalidate_narrowing_exact : ctx -> Name_res.env -> string -> unit
val narrowing_ty : ctx -> Name_res.env -> string -> Hir.ty option

val narrowing_of :
  ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr ->
  (string * Hir.ty * Hir.ty * Span.t) option

val narrowing_active : ctx -> Name_res.env -> string -> bool
val mutated_names : Va_syntax.Ast.block -> string list
val normalize_module_id : string -> string
val module_id_of_alias : ctx -> string -> string
val imported_key : string -> string -> string
val imported_lookup : (string * 'a) list -> string -> string -> 'a option
val imported_lookup_exact : (string * 'a) list -> string -> string -> 'a option
val diagnostics : ctx -> Diagnostic.t list
val has_errors : ctx -> bool
