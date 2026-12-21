open Va_base
(** Lexical tokens. Skeleton placeholder. *)

type kind = Eof | Ident | Literal | Punct

type t = {
  kind : kind;
  lexeme : string;
  span : Span.t;
}

val show : t -> string
