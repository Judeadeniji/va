(* Formatting goes through the AST pretty-printer only. Invalid syntax
   is left untouched here; the fmt command reports parse diagnostics
   before reaching this point, and LSP formatting becomes a no-op. *)

let format_source source =
  match Va_syntax.Format.format_source Va_base.Target.default source with
  | Ok formatted -> formatted
  | Error _ -> source
