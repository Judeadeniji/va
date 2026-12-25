open Va_base
module Token = Va_syntax.Token

let target = Test_harness.default_target

let tokens_exn source =
  match Va_syntax.Lexer.tokenize target source with
  | Ok tokens -> tokens
  | Error diags ->
      failwith (String.concat "; " (List.map Diagnostic.show diags))

let print_kinds source =
  let width = 120 in
  let items =
    List.map
      (fun (tok : Token.t) ->
        Printf.sprintf "%s(%S)" (Token.kind_to_string tok.kind) tok.lexeme)
      (tokens_exn source)
  in
  let rec go line_len = function
    | [] -> if line_len > 0 then print_newline ()
    | item :: rest ->
        if line_len > 0 && line_len + 1 + String.length item > width then (
          print_newline ();
          print_string item;
          go (String.length item) rest)
        else (
          if line_len > 0 then print_char ' ';
          print_string item;
          let next_len =
            String.length item + if line_len = 0 then 0 else line_len + 1
          in
          go next_len rest)
  in
  go 0 items
