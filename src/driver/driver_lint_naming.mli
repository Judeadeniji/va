val warnings :
  Driver_lint_config.t ->
  Driver_lint_allow.t ->
  Va_syntax.Ast.file ->
  Va_base.Diagnostic.t list
(** Naming-convention diagnostics (W0013), only when the [naming] family level
    is not [allow]: snake_case functions, variables, parameters, captures, and
    fields; CamelCase types, variants, and type functions; SCREAMING_SNAKE_CASE
    [const] and [comptime const] bindings. Exempt: [extern] declarations and
    their parameters, fields of a [#[c]] struct, imports, re-exports that keep
    the target's name, type-valued constants, and names starting with [_]. *)
