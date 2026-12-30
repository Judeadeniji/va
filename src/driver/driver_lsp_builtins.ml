(* The compiler-known panic family: [panic], [assert], [debug_assert],
   and the [unreachable] expression. Signatures mirror the function
   types the type checker assigns in [typeck_name.ml]; docs mirror
   the book's panic chapter. When the type checker changes one of
   these, update this catalogue in the same change. *)

type t = {
  name : string;
  signature : string;
  params : string list;
  doc : string;
  snippet : string;
}

let all =
  [
    {
      name = "assert";
      signature = "fn assert(cond: bool, msg: str): void";
      params = [ "cond: bool"; "msg: str" ];
      doc =
        "Panic with msg when cond is false; do nothing when it is true. Always \
         checked, in every build mode. No import needed.";
      snippet = "assert($1, \"$2\")";
    };
    {
      name = "debug_assert";
      signature = "fn debug_assert(cond: bool, msg: str): void";
      params = [ "cond: bool"; "msg: str" ];
      doc =
        "Like assert, but stripped in release-fast builds: the call and its \
         arguments are removed, so cond must not carry side effects the \
         program needs. No import needed.";
      snippet = "debug_assert($1, \"$2\")";
    };
    {
      name = "panic";
      signature = "fn panic(msg: str): never";
      params = [ "msg: str" ];
      doc =
        "Abort the current task with msg, a source location, and a stack \
         backtrace; the process exits with code 101. Deferred code runs during \
         unwinding, errdefer does not. No import needed.";
      snippet = "panic(\"$1\")";
    };
    {
      name = "unreachable";
      signature = "unreachable: never";
      params = [];
      doc =
        "Mark a path that cannot happen. Reaching it is an ordinary panic, not \
         undefined behavior, and it counts as an exit path for return \
         checking.";
      snippet = "unreachable";
    };
  ]

let find name = List.find_opt (fun builtin -> builtin.name = name) all

(* A use, not a spelling: a bare name expression for the functions,
   the dedicated expression for [unreachable]. Fields, named
   arguments, record fields, and declarations named [assert] parse
   as other nodes and never match. *)
let at target text offset =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  Driver_lsp_action_edit.all_exprs file
  |> List.find_map (fun (e : Va_syntax.Ast.expr) ->
      let span = e.espan in
      if span.Va_base.Span.start_off <= offset && offset < span.end_off then
        match e.edesc with
        | Va_syntax.Ast.Expr_name [ id ] ->
            Option.map
              (fun builtin -> (builtin, span.start_off, span.end_off))
              (find id.name)
        | Va_syntax.Ast.Expr_unreachable ->
            Option.map
              (fun builtin -> (builtin, span.start_off, span.end_off))
              (find "unreachable")
        | _ -> None
      else None)

let hover_markdown builtin =
  "```va\n" ^ builtin.signature ^ "\n```\n\n" ^ builtin.doc

let hover_json text builtin start stop =
  Driver_lsp_json.JObj
    [
      ( "contents",
        Driver_lsp_json.JObj
          [
            ("kind", Driver_lsp_json.JStr "markdown");
            ("value", Driver_lsp_json.JStr (hover_markdown builtin));
          ] );
      ("range", Driver_lsp_pos.range_json text start stop);
    ]
