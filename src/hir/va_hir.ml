open Va_base
open Va_syntax
module Hir = Hir
module Builtin_prune = Builtin_prune
module Name_res = Name_res
module Typeck = Typeck
module Hir_pp = Hir_pp

let lower_expr ~target (e : Ast.expr) =
  let hir = { Hir.hexpr_desc = Hir.Placeholder; hexpr_span = e.Ast.espan } in
  let hir = Builtin_prune.prune_expr target hir in
  match Name_res.resolve_expr target hir with
  | Error _ as err -> err
  | Ok hir -> Typeck.check_expr target hir

let lower_item ~target (i : Ast.item) =
  let hir = { Hir.hitem_desc = Hir.Placeholder; hitem_span = i.Ast.ispan } in
  let hir = Builtin_prune.prune_item target hir in
  match Name_res.resolve_item target hir with
  | Error _ as err -> err
  | Ok hir -> Typeck.check_item target hir

let lower_module ~target ?(name = "<module>") source =
  match Va_syntax.parse_file target source with
  | Error _ as err -> err
  | Ok file ->
      let rec go acc = function
        | [] -> Ok { Hir.mname = name; mitems = List.rev acc }
        | item :: rest -> (
            match lower_item ~target item with
            | Error _ as err -> err
            | Ok item -> go (item :: acc) rest)
      in
      go [] file.Ast.fitems
