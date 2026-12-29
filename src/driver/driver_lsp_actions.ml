(* Code actions facade: quick fixes, refactors, and source.fixAll,
   filtered by the kinds the client asked for. Format and organize
   imports stay with the server loop, which owns the formatter. *)

let wanted only kind =
  only = []
  || List.exists
       (fun prefix ->
         kind = prefix || String.starts_with ~prefix:(prefix ^ ".") kind)
       only

let code_actions ~cache ~roots ~documents ~uri target text ~range ~only =
  let quick =
    if wanted only "quickfix" then
      Driver_lsp_actions_quick.quick_fixes ~cache ~roots ~documents ~uri target
        text ~range
    else []
  in
  let refactor =
    if wanted only "refactor" then
      Driver_lsp_actions_refactor.refactor_actions ~cache ~roots ~documents ~uri
        target text ~range
    else []
  in
  let fix_all =
    if wanted only "source.fixAll" then
      Driver_lsp_actions_quick.fix_all ~cache ~roots ~documents ~uri target text
    else []
  in
  quick @ refactor @ fix_all
