open Va_base
open Va_hir
module Mir = Mir
module Lower_hir = Lower_hir
module Flow_check = Flow_check
module Escape_check = Escape_check
module Mir_pp = Mir_pp
module Mir_specialize = Mir_specialize
module Mir_tail = Mir_tail
module Mir_checked_loop = Mir_checked_loop

let lower_fn ~target (item : Hir.item) : Mir.fn = Lower_hir.lower_fn target item

let lower_module_with_warnings ~target (hir : Hir.module_) =
  let mir = Lower_hir.lower_module target hir in
  match Flow_check.check target mir with
  | Error _ as err -> err
  | Ok warnings -> (
      match Escape_check.check target mir with
      | Error _ as err -> err
      | Ok () -> Ok (Mir_checked_loop.version (Mir_tail.eliminate mir), warnings)
      )

let lower_module ~target hir =
  match lower_module_with_warnings ~target hir with
  | Ok (mir, _) -> Ok mir
  | Error _ as err -> err
