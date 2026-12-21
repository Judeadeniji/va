open Va_base
let tokenize _target source =
  let span = Span.make 0 (String.length source) in
  Ok [ { Token.kind = Token.Punct; lexeme = source; span } ]
