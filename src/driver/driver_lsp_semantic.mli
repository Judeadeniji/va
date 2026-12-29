(** Semantic tokens for the language server, classified from the lexer token
    stream plus declaration information from the recovered AST. *)

val token_types : string list
(** Legend order shared with the editor client. *)

val token_modifiers : string list
val legend_json : Driver_lsp_json.json

val full : uri:string -> Va_base.Target.t -> string -> Driver_lsp_json.json
(** LSP SemanticTokens value with delta-encoded data. Tokens are sorted,
    non-overlapping, and split at line boundaries. *)
