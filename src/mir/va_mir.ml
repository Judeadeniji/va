open Va_base
open Va_hir
module Mir = Mir
module Lower_hir = Lower_hir
module Flow_check = Flow_check
module Escape_check = Escape_check
module Mir_pp = Mir_pp

let lower_fn ~target (item : Hir.item) : Mir.fn = Lower_hir.lower_fn target item

let lower_module ~target (hir : Hir.module_) =
  let mir = Lower_hir.lower_module target hir in
  match Flow_check.check target mir with
  | Error _ as err -> err
  | Ok () -> (
      match Escape_check.check target mir with
      | Error _ as err -> err
      | Ok () -> Ok mir)
