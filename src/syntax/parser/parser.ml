open Va_base
let placeholder_span source = Span.make 0 (String.length source)

let parse_expr _target source =
  Ok { Ast.edesc = Ast.Placeholder; espan = placeholder_span source }

let parse_stmt _target source =
  Ok { Ast.sdesc = Ast.Placeholder; sspan = placeholder_span source }

let parse_file _target source =
  Ok { Ast.fitems = []; fspan = placeholder_span source }
