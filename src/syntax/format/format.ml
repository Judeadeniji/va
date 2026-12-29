open Va_base
module D = Format_doc

let ( ^^ ) = D.( ^^ )

module T = Format_trivia

let printers =
  let rec p =
    {
      T.expr = (fun st ~ctx e -> Format_expr.expr p st ~ctx e);
      block = (fun st ~force b -> Format_expr.block p st ~force b);
      item = (fun st item -> Format_item.item p st item);
      ty = (fun st ~ctx t -> Format_type.ty p st ~ctx t);
    }
  in
  p

let format_file source file =
  let st = T.make source in
  let items =
    T.seq st ~close_off:(String.length source)
      (List.map (Format_item.item_elem printers st) file.Ast.fitems)
  in
  let doc =
    match T.shebang st with
    | Some line -> D.text line ^^ D.hardline ^^ items
    | None -> items
  in
  let text = D.render ~width:100 doc in
  let text =
    let n = ref (String.length text) in
    while !n > 0 && text.[!n - 1] = '\n' do
      decr n
    done;
    String.sub text 0 !n
  in
  text ^ "\n"

let format_source target source =
  match Parser.parse_file target source with
  | Error diags -> Error diags
  | Ok file -> (
      try Ok (format_file source file)
      with T.Unrepresentable ->
        Error
          [
            Diagnostic.error ~code:"E0108" ~span:Span.dummy
              "the formatter could not print this file faithfully, so \
               it                was left unchanged. Please report the file as \
               a formatter                bug";
          ])
