open Va_base

(** Lexical tokens with exact UTF-8 byte spans (D-DIA-5). Pure data. *)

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

val keyword_to_string : keyword -> string
val keyword_of_string : string -> keyword option
val literal_to_string : literal -> string
val doc_style_to_string : doc_style -> string
val punct_to_string : punct -> string
val kind_to_string : kind -> string
val show : t -> string
