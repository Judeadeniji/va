(** Document and workspace symbols for the language server. *)

val document_symbols :
  uri:string -> Va_base.Target.t -> string -> Driver_lsp_json.json list
(** Hierarchical LSP DocumentSymbol values: functions, structs with fields,
    enums with variants, types, bindings, and test or bench blocks. *)

val workspace_symbols :
  ?roots:string list ->
  documents:(string * string) list ->
  Va_base.Target.t ->
  string ->
  Driver_lsp_json.json list
(** LSP SymbolInformation values across open documents and the modules they
    import, filtered by a case-insensitive substring query. *)
