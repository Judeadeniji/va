open Typeck_state
module Ast = Va_syntax.Ast

val process : ctx -> decls -> Ast.file -> Ast.file * Va_base.Diagnostic.t list
(** Validate method definitions and desugar owner binders into leading type
    parameters. *)
