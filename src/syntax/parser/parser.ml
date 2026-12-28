open Va_base
module S = Parser_state

(* Tie the mutually recursive parser parts together. Each field is a
   closure over [ps] itself, so the record is built once per parse with no
   global state. *)
let make_parsers () =
  let rec ps =
    {
      S.p_expr = (fun st min_bp -> Parser_expr.parse_expr ps st min_bp);
      p_block = (fun st -> Parser_stmt.parse_block ps st);
      p_stmt = (fun st -> Parser_stmt.parse_stmt ps st);
      p_type = (fun st -> Parser_type.parse_type ps st);
      p_pattern = (fun st -> Parser_pattern.parse_pattern ps st);
      p_item = (fun st -> Parser_item.parse_item ps st);
      p_params = (fun st -> Parser_type.parse_params ps st);
      p_fn_sig_tail =
        (fun st params -> Parser_type.parse_fn_sig_tail ps st params);
      p_if = (fun st comptime -> Parser_control.parse_if ps st comptime);
      p_while = (fun st label -> Parser_control.parse_while ps st label);
      p_switch = (fun st -> Parser_control.parse_switch ps st);
    }
  in
  ps

let sort_diags diags =
  List.stable_sort
    (fun a b ->
      compare a.Diagnostic.span.Span.start_off b.Diagnostic.span.Span.start_off)
    diags

let run target source parse =
  let lexed = Lexer.tokenize_recover target source in
  let st = S.make lexed.Lexer.tokens in
  let ps = make_parsers () in
  let value = parse ps st in
  S.skip_newlines st;
  if not (S.at_eof st) then
    S.error_here st ~code:"E0112"
      (Printf.sprintf "unexpected %s after end of input"
         (S.describe (S.peek st)));
  let diags = sort_diags (lexed.Lexer.diagnostics @ S.diagnostics st) in
  (value, diags)

let to_result (value, diags) =
  match diags with [] -> Ok value | _ -> Error diags

let parse_expr_recover target source =
  run target source (fun ps st -> ps.S.p_expr st 0)

let parse_expr target source = to_result (parse_expr_recover target source)

let parse_stmt target source =
  to_result (run target source (fun ps st -> ps.S.p_stmt st))

let parse_type target source =
  to_result (run target source (fun ps st -> ps.S.p_type st))

let parse_file_recover target source =
  run target source (fun ps st ->
      let items = Parser_item.parse_file_items ps st in
      { Ast.fitems = items; fspan = Span.make 0 (String.length source) })

let parse_file target source = to_result (parse_file_recover target source)
