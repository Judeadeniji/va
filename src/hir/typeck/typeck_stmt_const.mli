val pattern_names : Va_syntax.Ast.pattern -> string list
val shadow_comptime : Typeck_state.ctx -> string list -> Typeck_state.ctx

val add_comptime :
  ?width:string ->
  Typeck_state.ctx ->
  string ->
  Typeck_comptime.value ->
  Typeck_state.ctx

val reads_runtime_local :
  Typeck_state.ctx -> Name_res.env -> Va_syntax.Ast.expr -> bool

val eval_const_init :
  Typeck_state.ctx ->
  Va_syntax.Ast.expr ->
  (Typeck_comptime.value, string option) result

val check_const_range :
  Typeck_state.ctx ->
  Va_base.Span.t ->
  string ->
  Hir.ty option ->
  Typeck_comptime.value ->
  unit

val const_pattern_values :
  Va_syntax.Ast.pattern ->
  Typeck_comptime.value ->
  (string * Typeck_comptime.value) list option

val eval_module_consts :
  Typeck_state.ctx ->
  Typeck_comptime.fn_decl list ->
  (string * Typeck_comptime.value) list ->
  (string * string) list ->
  Va_syntax.Ast.item list ->
  (string * Typeck_comptime.value) list
  * (string * string) list
  * string list
  * (Va_base.Span.t * string) list

val width_name_of_ty : Hir.ty -> string option

val comptime_ctx_of_init :
  ?width:string ->
  Typeck_state.ctx ->
  Name_res.env ->
  Va_syntax.Ast.pattern ->
  Va_syntax.Ast.expr ->
  Typeck_state.ctx
