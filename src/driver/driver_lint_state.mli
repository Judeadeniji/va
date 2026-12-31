(** Shared lint walker state. Severity comes from the family registry levels:
    enforced families default to deny (errors), style families to warn, naming
    to allow. All travel in the warning channel so levels and [#[allow]] apply
    before the driver fails the build; inside a test block a deny is capped at a
    warning. *)

type binding = {
  bname : string;
  bspan : Va_base.Span.t;
  bkind : string;
  mutable breads : int;
  bactive : Driver_lint_allow.record list;
  mutable bkw_fix : (Va_base.Span.t * string) option;
  bvar : bool;
  bexempt_unused : bool;
  bhas_init : bool;
  bin_test : bool;
  bty : string option;
  mutable bwrites : int;
  mutable baddr : bool;
}

type void_return = Not_void | Pure_void | Void_error_union

type state = {
  config : Driver_lint_config.t;
  tracker : Driver_lint_allow.t;
  mutable active : Driver_lint_allow.record list;
  mutable declare_bindings : bool;
  mutable module_conditional : bool;
  mutable diags : Va_base.Diagnostic.t list;
  mutable bindings : binding list;
  mutable scopes : (string * binding) list list;
  mutable narrowed : (string * bool) list;
  mutable loop_depth : int;
  mutable item_depth : int;
  mutable unsafe_depth : int;
  mutable fn_depth : int;
  mutable block_depth : int;
  mutable in_test : int;
  mutable mutable_globals : string list;
  mutable stmt_if : bool;
  mutable next_block_is_fn : bool;
  mutable fn_void : void_return;
  mutable cur_last : bool;
  mutable cur_fn_block : bool;
  mutable dup_spans : Va_base.Span.t list;
}

val make_state : Driver_lint_config.t -> Driver_lint_allow.t -> state

val warn :
  state ->
  ?fix:Va_base.Diagnostic.fix ->
  string ->
  Va_base.Span.t ->
  string ->
  unit

val note_site : state -> string -> unit
(** Mark an allow for a family produced by another pass as used at a plausible
    site, so it is not reported unused. *)

val lookup : state -> string -> binding option

val declare :
  ?is_var:bool ->
  ?exempt_unused:bool ->
  ?has_init:bool ->
  ?ty:string ->
  state ->
  string ->
  Va_syntax.Ast.ident ->
  binding

val mark_read : state -> string -> unit
val names_with_ty : state -> string list -> string list
val ty_of_name : state -> string -> string option
val warn_empty : state -> Va_syntax.Ast.block -> string -> unit
val with_scope : state -> (unit -> unit) -> unit
val with_allow : state -> Va_syntax.Ast.item -> (unit -> unit) -> unit
val mark_root_write : state -> Va_syntax.Ast.expr -> unit
val mark_root_addr : state -> Va_syntax.Ast.expr -> unit
val ret_void_kind : Va_syntax.Ast.ty option -> void_return
