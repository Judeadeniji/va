open Va_base

(* Per-source facts derived from one parse: the recovered AST, its
   parse diagnostics, the import literals this target selects, and
   the import anchor spans. Cached by content digest across
   requests so an unchanged dependency (the whole standard library
   on every keystroke) is read and hashed, not re-parsed twice. *)
type t = {
  parsed : Va_syntax.Ast.file;
  parse_diags : Diagnostic.t list;
  literals : string list;
  import_sites : (string * Span.t) list;
}

type table = (string, t) Driver_lsp_cache.t

let create_table () = Driver_lsp_cache.create ~cap:160

let dedupe_literals literals =
  let seen = ref [] in
  List.filter
    (fun literal ->
      if List.mem literal !seen then false
      else (
        seen := literal :: !seen;
        true))
    literals

let of_source table target source =
  let key =
    Va_base.Target.target_name target
    ^ "\x00"
    ^ Digest.to_hex (Digest.string source)
  in
  match Driver_lsp_cache.find_opt table key with
  | Some facts -> facts
  | None ->
      let parsed, parse_diags =
        Va_syntax.Parser.parse_file_recover target source
      in
      (* Anchor spans are the quoted path strings, matching the
         compiler: an import diagnostic blames "@import(\"helpers\")"
         at the string, not at the binding name. *)
      let import_sites =
        Driver_modules.imports_with_spans_of_parsed target parsed
      in
      let facts =
        {
          parsed;
          parse_diags;
          literals =
            dedupe_literals (Driver_modules.imports_of_parsed target parsed);
          import_sites;
        }
      in
      Driver_lsp_cache.replace table key facts;
      facts
