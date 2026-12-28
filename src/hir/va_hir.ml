module Hir = Hir
module Builtin_prune = Builtin_prune
module Name_res = Name_res
module Typeck = Typeck
module Hir_pp = Hir_pp

let lower_file ~target ~name file = Typeck.lower_file ~target ~name file

let lower_module ~target ?(name = "main") source =
  match Va_syntax.Parser.parse_file_recover target source with
  | _, (_ :: _ as diags) -> Error diags
  | file, [] -> Typeck.lower_file ~target ~name file

let lower_expr ~target source =
  match Va_syntax.Parser.parse_expr_recover target source with
  | _, (_ :: _ as diags) -> Error diags
  | expr, [] -> Typeck.lower_expr ~target expr
