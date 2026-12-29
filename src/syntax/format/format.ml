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

(* An [extern "c" fn(...): T] callback type loses its linkage in the AST
   (it becomes a plain [Ty_fn]), so such files cannot be printed from the
   AST. Detect the token pattern: [extern] ... [fn] immediately followed
   by [(] rather than a function name. *)
let has_extern_fn_type target source =
  let lexed = Lexer.tokenize_recover target source in
  let tokens =
    List.filter (fun tok -> tok.Token.kind <> Token.Newline) lexed.Lexer.tokens
  in
  let rec go = function
    | { Token.kind = Token.Keyword Token.Extern; _ } :: rest -> (
        let rest =
          match rest with
          | { Token.kind = Token.Literal Token.String; _ } :: rest -> rest
          | rest -> rest
        in
        match rest with
        | { Token.kind = Token.Keyword Token.Fn; _ }
          :: { Token.kind = Token.Punct Token.LParen; _ }
          :: _ ->
            true
        | _ -> go rest)
    | _ :: rest -> go rest
    | [] -> false
  in
  go tokens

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
      if has_extern_fn_type target source then Ok None
      else
        try Ok (Some (format_file source file))
        with T.Unrepresentable -> Ok None)
