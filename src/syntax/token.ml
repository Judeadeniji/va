open Va_base

type keyword =
  | Fn
  | Var
  | Const
  | Type
  | Struct
  | Enum
  | Pub
  | Return
  | If
  | Else
  | Switch
  | Case
  | For
  | While
  | Break
  | Continue
  | Defer
  | Errdefer
  | True
  | False
  | Null
  | In
  | Is
  | Comptime
  | Extern
  | Asm
  | Unsafe
  | Error

type literal = Int | Float | String | Raw_string | Fenced_string | Char
type doc_style = Line_doc | Block_doc

type punct =
  | LParen
  | RParen
  | LBracket
  | RBracket
  | LBrace
  | RBrace
  | Comma
  | Colon
  | Dot
  | Dot_question
  | Dot_dot
  | Dot_dot_eq
  | Ellipsis
  | Question
  | Fat_arrow
  | Plus
  | Minus
  | Star
  | Slash
  | Percent
  | Amp
  | Pipe
  | Caret
  | Tilde
  | Bang
  | Shl
  | Shr
  | Amp_amp
  | Pipe_pipe
  | Eq
  | Eq_eq
  | Not_eq
  | Lt
  | Le
  | Gt
  | Ge
  | Plus_eq
  | Minus_eq
  | Star_eq
  | Slash_eq
  | Percent_eq
  | Amp_eq
  | Pipe_eq
  | Caret_eq
  | Shl_eq
  | Shr_eq
  | Plus_percent
  | Minus_percent
  | Star_percent
  | Plus_pipe
  | Minus_pipe
  | Star_pipe
  | Plus_pipe_eq
  | Minus_pipe_eq
  | Star_pipe_eq

type kind =
  | Eof
  | Ident
  | Keyword of keyword
  | Literal of literal
  | Attribute_open
  | Intrinsic
  | Doc_comment of doc_style
  | Newline
  | Punct of punct

type t = { kind : kind; lexeme : string; span : Span.t }

let keyword_to_string = function
  | Fn -> "fn"
  | Var -> "var"
  | Const -> "const"
  | Type -> "type"
  | Struct -> "struct"
  | Enum -> "enum"
  | Pub -> "pub"
  | Return -> "return"
  | If -> "if"
  | Else -> "else"
  | Switch -> "switch"
  | Case -> "case"
  | For -> "for"
  | While -> "while"
  | Break -> "break"
  | Continue -> "continue"
  | Defer -> "defer"
  | Errdefer -> "errdefer"
  | True -> "true"
  | False -> "false"
  | Null -> "null"
  | In -> "in"
  | Is -> "is"
  | Comptime -> "comptime"
  | Extern -> "extern"
  | Asm -> "asm"
  | Unsafe -> "unsafe"
  | Error -> "error"

let keyword_of_string = function
  | "fn" -> Some Fn
  | "var" -> Some Var
  | "const" -> Some Const
  | "type" -> Some Type
  | "struct" -> Some Struct
  | "enum" -> Some Enum
  | "pub" -> Some Pub
  | "return" -> Some Return
  | "if" -> Some If
  | "else" -> Some Else
  | "switch" -> Some Switch
  | "case" -> Some Case
  | "for" -> Some For
  | "while" -> Some While
  | "break" -> Some Break
  | "continue" -> Some Continue
  | "defer" -> Some Defer
  | "errdefer" -> Some Errdefer
  | "true" -> Some True
  | "false" -> Some False
  | "null" -> Some Null
  | "in" -> Some In
  | "is" -> Some Is
  | "comptime" -> Some Comptime
  | "extern" -> Some Extern
  | "asm" -> Some Asm
  | "unsafe" -> Some Unsafe
  | "error" -> Some Error
  | _ -> None

let literal_to_string = function
  | Int -> "int"
  | Float -> "float"
  | String -> "string"
  | Raw_string -> "raw_string"
  | Fenced_string -> "fenced_string"
  | Char -> "char"

let doc_style_to_string = function
  | Line_doc -> "line_doc"
  | Block_doc -> "block_doc"

let punct_to_string = function
  | LParen -> "("
  | RParen -> ")"
  | LBracket -> "["
  | RBracket -> "]"
  | LBrace -> "{"
  | RBrace -> "}"
  | Comma -> ","
  | Colon -> ":"
  | Dot -> "."
  | Dot_question -> ".?"
  | Dot_dot -> ".."
  | Dot_dot_eq -> "..="
  | Ellipsis -> "..."
  | Question -> "?"
  | Fat_arrow -> "=>"
  | Plus -> "+"
  | Minus -> "-"
  | Star -> "*"
  | Slash -> "/"
  | Percent -> "%"
  | Amp -> "&"
  | Pipe -> "|"
  | Caret -> "^"
  | Tilde -> "~"
  | Bang -> "!"
  | Shl -> "<<"
  | Shr -> ">>"
  | Amp_amp -> "&&"
  | Pipe_pipe -> "||"
  | Eq -> "="
  | Eq_eq -> "=="
  | Not_eq -> "!="
  | Lt -> "<"
  | Le -> "<="
  | Gt -> ">"
  | Ge -> ">="
  | Plus_eq -> "+="
  | Minus_eq -> "-="
  | Star_eq -> "*="
  | Slash_eq -> "/="
  | Percent_eq -> "%="
  | Amp_eq -> "&="
  | Pipe_eq -> "|="
  | Caret_eq -> "^="
  | Shl_eq -> "<<="
  | Shr_eq -> ">>="
  | Plus_percent -> "+%"
  | Minus_percent -> "-%"
  | Star_percent -> "*%"
  | Plus_pipe -> "+|"
  | Minus_pipe -> "-|"
  | Star_pipe -> "*|"
  | Plus_pipe_eq -> "+|="
  | Minus_pipe_eq -> "-|="
  | Star_pipe_eq -> "*|="

let kind_to_string = function
  | Eof -> "eof"
  | Ident -> "ident"
  | Keyword kw -> keyword_to_string kw
  | Literal lit -> literal_to_string lit
  | Attribute_open -> "#["
  | Intrinsic -> "intrinsic"
  | Doc_comment style -> doc_style_to_string style
  | Newline -> "newline"
  | Punct punct -> punct_to_string punct

let show tok =
  Printf.sprintf "%s(%S) %s" (kind_to_string tok.kind) tok.lexeme
    (Span.show tok.span)
