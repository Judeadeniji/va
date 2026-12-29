(** Range and on-type formatting for the language server.

    The VA formatter is whole-file only, so range formatting formats the whole
    document and returns the single changed region when it intersects the
    requested range. Applying that edit gives exactly the whole-file formatted
    text; when the changed region lies outside the selection, no edits are
    returned rather than reformatting code the user did not select. *)

val range_edits :
  format_source:(string -> string) ->
  string ->
  int * int ->
  Driver_lsp_json.json list
(** LSP TextEdit values for [textDocument/rangeFormatting]. The byte range is
    the selection; the returned edit is confined to the lines the formatter
    actually changed, which may extend past the selection when one changed
    region spans it. Formatting an already formatted document, or a selection
    with no changes inside it, returns no edits, so the operation is idempotent.
*)

val on_type_edits :
  Va_base.Target.t ->
  string ->
  int ->
  ch:string ->
  tab_size:int ->
  insert_spaces:bool ->
  Driver_lsp_json.json list
(** LSP TextEdit values for [textDocument/onTypeFormatting]. Only two triggers
    are supported, matching what the server advertises: newline indents the new
    line to the bracket depth at that point (one extra level after a
    [case ... =>] arm, one less when the line starts with a closing bracket, and
    a brace pair split over two lines gets its middle line), and a closing brace
    typed at the start of a line dedents that line. Anything else, including
    typing inside a string or comment, returns no edits. *)
