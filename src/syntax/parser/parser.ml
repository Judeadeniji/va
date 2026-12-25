open Va_base

let placeholder_span source = Span.make 0 (String.length source)

let parse_expr _target source =
  Ok { Ast.edesc = Ast.Placeholder; espan = placeholder_span source }

let parse_stmt _target source =
  Ok { Ast.sdesc = Ast.Placeholder; sspan = placeholder_span source }

let parse_file _target source =
  let span = placeholder_span source in
  Ok
    {
      Ast.fitems = [ { Ast.idesc = Ast.Placeholder; ispan = span } ];
      fspan = span;
    }
