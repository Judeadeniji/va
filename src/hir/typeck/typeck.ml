module Typeck_state = Typeck_state
module Typeck_types = Typeck_types
module Typeck_stdlib = Typeck_stdlib
module Typeck_expr_common = Typeck_expr_common
module Typeck_name = Typeck_name
module Typeck_ops = Typeck_ops
module Typeck_control = Typeck_control
module Typeck_fmt = Typeck_fmt
module Typeck_expr = Typeck_expr
module Typeck_call = Typeck_call
module Typeck_stmt = Typeck_stmt
module Typeck_item = Typeck_item
module Typeck_comptime = Typeck_comptime

let rec checker : Typeck_state.checker =
  {
    Typeck_state.expr =
      (fun ctx env ~expected e -> Typeck_expr.check checker ctx env ~expected e);
    block =
      (fun ctx env ~expected b ->
        Typeck_stmt.check_block checker ctx env ~expected b);
    stmt = (fun ctx env s -> Typeck_stmt.check_stmt checker ctx env s);
    pattern =
      (fun ctx env ty mutable_ p ->
        Typeck_stmt.check_pattern checker ctx env ty mutable_ p);
    item = (fun ctx env i -> Typeck_item.check_item checker ctx env i);
  }

let lower_file ~target ~name ?user_modules ?imported_structs ?imported_enums
    ?imported_aliases file =
  Typeck_item.lower_file checker ~target ~name ?user_modules ?imported_structs
    ?imported_enums ?imported_aliases file

let lower_expr ~target expr =
  let ctx =
    Typeck_state.make_ctx ~target ~builtin_aliases:[ "builtin" ]
      { Typeck_state.structs = []; enums = []; aliases = [] }
  in
  let pruned = Builtin_prune.prune_expr target ~aliases:[ "builtin" ] expr in
  let he = Typeck_expr.check checker ctx Name_res.empty ~expected:None pruned in
  if Typeck_state.has_errors ctx then Error (Typeck_state.diagnostics ctx)
  else Ok he

let check_format_string template =
  let ctx =
    Typeck_state.make_ctx ~target:Va_base.Target.default ~builtin_aliases:[]
      { Typeck_state.structs = []; enums = []; aliases = [] }
  in
  Typeck_fmt.validate ctx Va_base.Span.dummy ~template ~positional:[]
    ~named:(fun _ -> None);
  if Typeck_state.has_errors ctx then Error (Typeck_state.diagnostics ctx)
  else Ok ()
