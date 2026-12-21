open Va_base
type kind = Eof | Ident | Literal | Punct

type t = {
  kind : kind;
  lexeme : string;
  span : Span.t;
}

let show tok = Printf.sprintf "%s(%S)" "token" tok.lexeme
