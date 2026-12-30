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
  bindings : (string * string * Span.t) list;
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
      let bindings =
        List.filter_map
          (fun (item : Va_syntax.Ast.item) ->
            match item.idesc with
            | Va_syntax.Ast.Item_binding b -> (
                match
                  (b.bpattern.pat_desc, Driver_lsp_decls.import_literal_of b)
                with
                | Va_syntax.Ast.Pat_name id, Some literal ->
                    Some (id.name, literal, id.nspan)
                | _ -> None)
            | _ -> None)
          parsed.fitems
      in
      let facts =
        {
          parsed;
          parse_diags;
          literals =
            dedupe_literals (Driver_modules.imports_of_parsed target parsed);
          bindings;
        }
      in
      Driver_lsp_cache.replace table key facts;
      facts
