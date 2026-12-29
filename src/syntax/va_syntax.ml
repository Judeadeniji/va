module Token = Token
module Lexer = Lexer
module Ast = Ast
module Parser = Parser
module Ast_pp = Ast_pp
module Format = Format

let parse_expr = Parser.parse_expr
let parse_stmt = Parser.parse_stmt
let parse_file = Parser.parse_file
