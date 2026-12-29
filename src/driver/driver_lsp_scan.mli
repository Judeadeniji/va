(** Lexer-based text scanning for the language server: identifier occurrences
    that skip strings and comments, brace matching, folding ranges, and
    selection ranges. *)

val tokens : Va_base.Target.t -> string -> Va_syntax.Token.t list
(** Recovered token stream without newlines or the end-of-file token. *)

val comments : Va_base.Target.t -> string -> (int * int) list
(** Byte spans of every comment, including doc comments. The lexer drops
    ordinary comments, so they are recovered by scanning the gaps. *)

val occurrences : Va_base.Target.t -> string -> string -> (int * int) list
(** Byte spans of identifier tokens equal to a name. Occurrences inside strings
    and comments do not count. *)

val qualified_occurrences :
  Va_base.Target.t -> string -> alias:string -> string -> (int * int) list
(** Byte spans of [alias.name] member occurrences; the span covers [name] only.
*)

val bare_occurrences : Va_base.Target.t -> string -> string -> (int * int) list
(** Identifier occurrences not preceded by a dot. *)

val brace_pairs : Va_base.Target.t -> string -> (int * int) list
(** Matched (open, close) byte offsets of brace tokens. *)

val folding_ranges : Va_base.Target.t -> string -> Driver_lsp_json.json list
(** LSP FoldingRange values for brace blocks, block comments, and groups of
    consecutive import lines. *)

val selection_range : Va_base.Target.t -> string -> int -> Driver_lsp_json.json
(** Nested LSP SelectionRange: word, line, enclosing brace blocks, file. *)

val highlight_kind : Va_base.Target.t -> string -> int -> int
(** LSP DocumentHighlightKind for an occurrence start offset: 3 (write) for
    declarations and assignment targets, 2 (read) otherwise. *)
