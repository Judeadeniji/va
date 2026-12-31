open Va_base

(** Name resolution environments (D-VAL-3 scope rules, D-VAL-4 shadowing,
    D-MOD-3 visibility).

    Resolution and typechecking run as one pass in [Typeck] (types decide
    several resolution questions: method receivers D-FUN-6, dot shorthand,
    conversion versus call D-TYP-12), so this module owns the scoped symbol
    environment that pass threads explicitly. No global state: environments are
    immutable values, innermost scope first. *)

type symbol_kind =
  | Local
  | Param
  | Module_fn
  | Module_binding
  | Extern_fn
  | Unsafe_fn
  | Import
  | Builtin_value

type decl_kind =
  | Decl_const
  | Decl_comptime_const
  | Decl_var
  | Decl_param
  | Decl_pattern
  | Decl_other

type symbol = {
  sname : string;
  sty : Hir.ty;
  smutable : bool;
  skind : symbol_kind;
  sdecl : decl_kind;
  svis : Hir.visibility;
  sspan : Span.t;
}

type env

val empty : env
val with_module : symbol list -> env
val push_scope : env -> env

val shadow_module : env -> symbol list -> env
(** Module symbols shadowing the environment's own, for checking declarations
    that are dead for non-target reasons. *)

val define : env -> symbol -> env * bool
(** [define env sym] adds [sym] to the innermost scope; the flag is [true] when
    the same scope already defined that name (redeclaration, distinct from
    shadowing an outer scope, D-VAL-4). *)

val lookup : env -> string -> symbol option
val lookup_module : env -> string -> symbol option
val module_symbols : env -> symbol list
val in_scope_names : env -> string list
