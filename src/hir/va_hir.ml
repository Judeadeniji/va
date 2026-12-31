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

(* Exported members with kind, initializer, and const value, as computed
   when the module was checked. *)
let members_of_module (m : Hir.module_) = m.Hir.mexports

(* [imports] maps each import literal to the canonical path of the
   defining file and its lowered module; nominal identity follows the
   canonical path, not the literal spelling. *)
let lower_parsed_with_imports ~target ?(name = "main") ?include_tests ~imports
    file =
  let user_modules =
    List.map
      (fun (literal, canonical, same_package, m) ->
        (literal, canonical, same_package, members_of_module m))
      imports
  in
  Typeck.lower_file ~target ~name ~user_modules ?include_tests file

let lower_module_with_imports ~target ?(name = "main") ~imports source =
  match Va_syntax.Parser.parse_file_recover target source with
  | _, (_ :: _ as diags) -> Error diags
  | file, [] -> lower_parsed_with_imports ~target ~name ~imports file
