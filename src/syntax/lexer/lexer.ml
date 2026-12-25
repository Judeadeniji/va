open Va_base

type output = { tokens : Token.t list; diagnostics : Diagnostic.t list }

let tokenize_recover target source =
  let tokens, diagnostics = Lexer_scan.tokenize_recover target source in
  { tokens; diagnostics }

let tokenize = Lexer_scan.tokenize
