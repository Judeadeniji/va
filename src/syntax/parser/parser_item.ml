open Va_base
module S = Parser_state

let collect_docs_attrs ps st =
  let rec go docs attrs =
    S.skip_newlines st;
    match S.peek_kind st with
    | Token.Doc_comment _ -> go (docs @ S.skip_docs st) attrs
    | Token.Attribute_open ->
        go docs (attrs @ Parser_type.parse_attributes ps st)
    | _ -> (docs, attrs)
  in
  go [] []

let parse_visibility st =
  if S.eat_keyword st Token.Pub then
    if S.at_punct st Token.LParen then
      match (S.peek2_kind st, S.peek_n_kind st 2) with
      | Token.Ident, Token.Punct Token.RParen
        when (S.peek st).Token.lexeme = "(" ->
          ignore (S.advance st);
          let inner = S.advance st in
          ignore (S.advance st);
          if inner.Token.lexeme = "package" then (
            S.error st ~code:"E0121" inner.Token.span
              "`pub(package)` does not exist: visibility is `pub` or unmarked. \
               A package exports only what its entry re-exports, so use `pub` \
               for a declaration other modules in the package need, or leave \
               it unmarked for this module only";
            Ast.Private)
          else (
            S.error st ~code:"E0121" inner.Token.span
              "only `pub` visibility exists, or no marker at all: remove the \
               parenthesised part";
            Ast.Pub)
      | _ -> Ast.Pub
    else Ast.Pub
  else Ast.Private

let binding_pattern ps st =
  match S.peek_kind st with
  | Token.Punct Token.LBracket -> ps.S.p_pattern st
  | Token.Ident -> (
      match S.peek2_kind st with
      | Token.Punct Token.LBrace -> ps.S.p_pattern st
      | _ ->
          let name = S.expect_ident st "a binding name" in
          if name.Ast.name = "_" then
            { Ast.pat_desc = Ast.Pat_wildcard; pat_span = name.Ast.nspan }
          else { Ast.pat_desc = Ast.Pat_name name; pat_span = name.Ast.nspan })
  | _ -> ps.S.p_pattern st

let parse_binding ps st kind vis =
  let start = (S.peek st).Token.span in
  let bpattern = binding_pattern ps st in
  let bty =
    if S.skip_newlines_before st Token.Colon && S.eat_punct st Token.Colon then (
      S.skip_newlines st;
      Some (ps.S.p_type st))
    else None
  in
  let binit =
    if S.skip_newlines_before st Token.Eq && S.eat_punct st Token.Eq then (
      S.skip_newlines st;
      Some (ps.S.p_expr st 0))
    else None
  in
  (match (kind, bty, binit) with
  | Ast.Bind_var, None, None ->
      S.error st ~code:"E0120" start
        "a `var` binding without an initializer requires a type annotation and \
         is zero-initialised: `var x: i32`"
  | Ast.Bind_var, _, _ -> ()
  | (Ast.Bind_const | Ast.Bind_comptime_const), _, None ->
      S.error st ~code:"E0120" start
        "immutable bindings require an initializer; only `var name: T` may \
         omit one"
  | (Ast.Bind_const | Ast.Bind_comptime_const), _, Some _ -> ());
  let end_span =
    match binit with
    | Some e -> e.Ast.espan
    | None -> (
        match bty with Some t -> t.Ast.tspan | None -> bpattern.Ast.pat_span)
  in
  ( { Ast.bkind = kind; bpattern; bty; binit; bvis = vis },
    S.span_join start end_span )

(* Bare [name = expr] is reassignment only, never a declaration. Parse the
   rest as a [const] binding for recovery so later names still resolve. *)
let parse_bare_declaration ps st vis tok =
  let name = tok.Token.lexeme in
  S.error st ~code:"E0120" tok.Token.span
    (Printf.sprintf
       "declarations need `const` or `var`: write `const %s = ...` for a value \
        that never changes, or `var %s = ...` if it changes. Bare `%s = ...` \
        only reassigns an existing `var`"
       name name name);
  parse_binding ps st Ast.Bind_const vis

let parse_bare_pattern_declaration ps st vis tok =
  S.error st ~code:"E0120" tok.Token.span
    "destructuring declarations need `const` or `var`: write `const [a, b] = \
     ...` for values that never change, or `var [a, b] = ...` if they change. \
     A bare pattern only reassigns existing `var` names";
  parse_binding ps st Ast.Bind_const vis

(* Owner-qualified method definition: [fn Arena.reset(self: *Arena)],
   [fn List(T: type).init(...)], [fn mem.Allocator.reset(...)],
   [fn Pair(Box(T: type), i32).m(...)]. Returns (owner type, type
   binders, value binders, method name); owner [None] for a plain
   function. A head argument [name: type] binds at any nesting depth;
   a bare name is a concrete type. [name: usize] is a value binder,
   reserved for comptime value owners. *)
let rec parse_head_arg ps st binders value_binders =
  let binder_ahead =
    match (S.peek_kind st, S.peek2_kind st) with
    | Token.Ident, Token.Punct Token.Colon -> true
    | _ -> false
  in
  if binder_ahead then (
    let id = S.expect_ident st "a type parameter name" in
    ignore (S.advance st);
    S.skip_newlines st;
    if S.eat_keyword st Token.Type then
      ( { Ast.tdesc = Ast.Ty_name [ id ]; tspan = id.Ast.nspan },
        id :: binders,
        value_binders )
    else
      let annotation = ps.S.p_type st in
      ( { Ast.tdesc = Ast.Ty_name [ id ]; tspan = id.Ast.nspan },
        binders,
        (id, annotation) :: value_binders ))
  else
    (* Nested applied pattern [Box(T: type)] or [collections.Box(u8)]:
       a path followed by parenthesised head arguments. Anything else
       is an ordinary concrete type. *)
    let rec scan_path i =
      match (S.peek_n_kind st i, S.peek_n_kind st (i + 1)) with
      | Token.Punct Token.Dot, Token.Ident -> scan_path (i + 2)
      | Token.Punct Token.LParen, _ -> Some i
      | _ -> None
    in
    let applied_ahead =
      match S.peek_kind st with
      | Token.Ident -> scan_path 1 <> None
      | _ -> false
    in
    if applied_ahead then (
      let first = S.expect_ident st "a type name" in
      let rec collect acc =
        if S.at_punct st Token.Dot then (
          ignore (S.advance st);
          let id = S.expect_ident st "a type name" in
          collect (id :: acc))
        else List.rev acc
      in
      let path = collect [ first ] in
      ignore (S.advance st);
      let args, binders, value_binders =
        parse_head_args ps st binders value_binders
      in
      ( { Ast.tdesc = Ast.Ty_applied (path, args); tspan = first.Ast.nspan },
        binders,
        value_binders ))
    else (ps.S.p_type st, binders, value_binders)

and parse_head_args ps st binders value_binders =
  S.skip_newlines st;
  if S.eat_punct st Token.RParen then ([], binders, value_binders)
  else
    let ty, binders, value_binders =
      parse_head_arg ps st binders value_binders
    in
    S.skip_newlines st;
    ignore (S.eat_punct st Token.Comma);
    let rest, binders, value_binders =
      parse_head_args ps st binders value_binders
    in
    (ty :: rest, binders, value_binders)

let parse_fn_name ps st =
  let first = S.expect_ident st "a function name" in
  (* Lookahead: segments [a.b.C], then either [(head).method] for an
     applied owner or [.method] already included in the segments. A
     plain function is one segment followed by its parameter list. *)
  let rec scan_segments i count =
    match (S.peek_n_kind st i, S.peek_n_kind st (i + 1)) with
    | Token.Punct Token.Dot, Token.Ident -> scan_segments (i + 2) (count + 1)
    | _ -> (i, count)
  in
  let after_segments, segment_count = scan_segments 0 1 in
  let applied_owner =
    match S.peek_n_kind st after_segments with
    | Token.Punct Token.LParen ->
        let rec scan depth i =
          match S.peek_n_kind st i with
          | Token.Punct Token.LParen -> scan (depth + 1) (i + 1)
          | Token.Punct Token.RParen ->
              if depth = 1 then
                match (S.peek_n_kind st (i + 1), S.peek_n_kind st (i + 2)) with
                | Token.Punct Token.Dot, Token.Ident -> true
                | _ -> false
              else scan (depth - 1) (i + 1)
          | Token.Eof -> false
          | _ -> scan depth (i + 1)
        in
        scan 0 after_segments
    | _ -> false
  in
  if applied_owner then (
    let rec collect acc =
      if S.at_punct st Token.Dot then (
        ignore (S.advance st);
        let id = S.expect_ident st "a type name" in
        collect (id :: acc))
      else List.rev acc
    in
    let path = collect [ first ] in
    ignore (S.advance st);
    let targs, binders, value_binders = parse_head_args ps st [] [] in
    ignore (S.expect_punct st Token.Dot "` .` after the owner type");
    let fname = S.expect_ident st "a method name" in
    ( Some { Ast.tdesc = Ast.Ty_applied (path, targs); tspan = first.Ast.nspan },
      List.rev binders,
      List.rev value_binders,
      fname ))
  else if segment_count >= 2 then
    let rec collect acc =
      if S.eat_punct st Token.Dot then
        let id = S.expect_ident st "a method name" in
        collect (id :: acc)
      else List.rev acc
    in
    match collect [ first ] with
    | [] | [ _ ] -> (None, [], [], first)
    | path ->
        let rec split = function
          | [ last ] -> ([], last)
          | x :: rest ->
              let owner, last = split rest in
              (x :: owner, last)
          | [] -> ([], first)
        in
        let owner_path, fname = split path in
        ( Some { Ast.tdesc = Ast.Ty_name owner_path; tspan = first.Ast.nspan },
          [],
          [],
          fname )
  else (None, [], [], first)

let rec parse_item ps st =
  let docs, attrs = collect_docs_attrs ps st in
  let start = (S.peek st).Token.span in
  let vis = parse_visibility st in
  if vis <> Ast.Private then S.skip_newlines st;
  let finish desc end_span =
    {
      Ast.idesc = desc;
      ispan = S.span_join start end_span;
      iattrs = attrs;
      idocs = docs;
    }
  in
  let funsafe = S.eat_keyword st Token.Unsafe in
  if funsafe then S.skip_newlines st;
  let tok = S.peek st in
  match tok.Token.kind with
  | Token.Keyword Token.Fn ->
      ignore (S.advance st);
      let fowner, fowner_binders, fowner_value_binders, fname =
        parse_fn_name ps st
      in
      Parser_type.reject_generics st "a function";
      let params = ps.S.p_params st in
      let fsig = ps.S.p_fn_sig_tail st params in
      S.skip_newlines st;
      let body = ps.S.p_block st in
      finish
        (Ast.Item_fn
           {
             fname;
             fowner;
             fowner_binders;
             fowner_value_binders;
             funsafe;
             fvis = vis;
             fsig;
             fextern = None;
             fbody = Some body;
           })
        body.Ast.bspan
  | Token.Keyword Token.Extern ->
      ignore (S.advance st);
      S.skip_newlines st;
      let linkage =
        match S.peek st with
        | { Token.kind = Token.Literal Token.String; lexeme; _ } ->
            ignore (S.advance st);
            Some lexeme
        | _ ->
            S.error_here st ~code:"E0108"
              "expected a linkage string after `extern`, e.g. `extern \"c\" fn \
               ...`";
            None
      in
      S.skip_newlines st;
      if S.eat_keyword st Token.Fn then (
        let fowner, _binders, _value_binders, fname = parse_fn_name ps st in
        (match fowner with
        | Some _ ->
            S.error st ~code:"E0324" fname.Ast.nspan
              "methods cannot be `extern`; declare a plain `extern` \
               function                and wrap it in a method"
        | None -> ());
        Parser_type.reject_generics st "a function";
        let params = ps.S.p_params st in
        let fsig = ps.S.p_fn_sig_tail st params in
        let body =
          if S.skip_newlines_before st Token.LBrace then Some (ps.S.p_block st)
          else None
        in
        let end_span =
          match body with
          | Some b -> b.Ast.bspan
          | None -> (
              match fsig.Ast.ret with
              | Some t -> t.Ast.tspan
              | None -> fname.Ast.nspan)
        in
        finish
          (Ast.Item_fn
             {
               fname;
               fowner = None;
               fowner_binders = [];
               fowner_value_binders = [];
               funsafe = false;
               fvis = vis;
               fsig;
               fextern = linkage;
               fbody = body;
             })
          end_span)
      else (
        S.error_here st ~code:"E0109" "expected `fn` after `extern \"...\"`";
        S.synchronise st;
        finish Ast.Item_invalid tok.Token.span)
  | Token.Keyword Token.Struct ->
      ignore (S.advance st);
      let sname = S.expect_ident st "a struct name" in
      Parser_type.reject_generics st "a struct";
      S.skip_newlines st;
      ignore (S.expect_punct st Token.LBrace "`{` after struct name");
      let sfields = Parser_type.parse_fields ps st in
      let close = S.peek st in
      ignore (S.expect_punct st Token.RBrace "`}` after struct fields");
      finish (Ast.Item_struct { sname; svis = vis; sfields }) close.Token.span
  | Token.Keyword Token.Enum ->
      ignore (S.advance st);
      let eerror =
        if S.at_punct st Token.LParen then (
          ignore (S.advance st);
          S.skip_newlines st;
          if S.eat_keyword st Token.Error then (
            S.skip_newlines st;
            ignore (S.expect_punct st Token.RParen "`)` after `enum(error`");
            true)
          else (
            S.error_here st ~code:"E0109" "expected `error` in `enum(error)`";
            S.synchronise st;
            false))
        else false
      in
      S.skip_newlines st;
      let ename = S.expect_ident st "an enum name" in
      Parser_type.reject_generics st "an enum";
      S.skip_newlines st;
      let ebacking =
        if S.eat_punct st Token.Colon then (
          S.skip_newlines st;
          Some (ps.S.p_type st))
        else None
      in
      S.skip_newlines st;
      ignore (S.expect_punct st Token.LBrace "`{` after enum name");
      let evariants = parse_variants ps st in
      let close = S.peek st in
      ignore (S.expect_punct st Token.RBrace "`}` after enum variants");
      finish
        (Ast.Item_enum { ename; evis = vis; ebacking; eerror; evariants })
        close.Token.span
  | Token.Keyword Token.Type ->
      ignore (S.advance st);
      let tname = S.expect_ident st "a type name" in
      Parser_type.reject_generics st "a type alias";
      S.skip_newlines st;
      ignore (S.expect_punct st Token.Eq "`=` in type alias");
      S.skip_newlines st;
      let tty = ps.S.p_type st in
      finish (Ast.Item_type_alias { tname; tvis = vis; tty }) tty.Ast.tspan
  | Token.Keyword Token.If ->
      let e = ps.S.p_expr st 0 in
      finish (Ast.Item_comptime (vis, e)) e.Ast.espan
  | Token.Keyword Token.Const ->
      ignore (S.advance st);
      S.skip_newlines st;
      let binding, end_span = parse_binding ps st Ast.Bind_const vis in
      finish (Ast.Item_binding binding) end_span
  | Token.Keyword Token.Var ->
      ignore (S.advance st);
      S.skip_newlines st;
      let binding, end_span = parse_binding ps st Ast.Bind_var vis in
      finish (Ast.Item_binding binding) end_span
  | Token.Keyword Token.Comptime -> (
      match S.peek2_kind st with
      | Token.Keyword Token.Const ->
          ignore (S.advance st);
          ignore (S.advance st);
          S.skip_newlines st;
          let binding, end_span =
            parse_binding ps st Ast.Bind_comptime_const vis
          in
          finish (Ast.Item_binding binding) end_span
      | Token.Keyword Token.If ->
          let e = ps.S.p_expr st 0 in
          finish (Ast.Item_comptime (vis, e)) e.Ast.espan
      | _ ->
          S.error_here st ~code:"E0109"
            "expected `const` or `if` after `comptime` here, for example \
             `comptime const limit = 10`";
          ignore (S.advance st);
          S.synchronise st;
          finish Ast.Item_invalid tok.Token.span)
  | Token.Ident
    when (tok.Token.lexeme = "test" || tok.Token.lexeme = "bench")
         &&
         match S.peek2_kind st with
         | Token.Literal (Token.String | Token.Raw_string) -> true
         | _ -> false ->
      let bench = tok.Token.lexeme = "bench" in
      ignore (S.advance st);
      let name_tok = S.advance st in
      let test_name =
        {
          Ast.lkind =
            (match name_tok.Token.kind with
            | Token.Literal kind -> Parser_type.literal_kind kind
            | _ -> Ast.Lit_string);
          ltext = name_tok.Token.lexeme;
          lspan = name_tok.Token.span;
        }
      in
      S.skip_newlines st;
      let body = ps.S.p_block st in
      finish
        (Ast.Item_test
           { test_name; test_bench = bench; test_vis = vis; test_body = body })
        body.Ast.bspan
  | Token.Ident when Option.is_some (S.removed_keyword tok.Token.lexeme) -> (
      match S.peek2_kind st with
      | Token.Punct (Token.Eq | Token.Colon) ->
          let binding, end_span = parse_bare_declaration ps st vis tok in
          finish (Ast.Item_binding binding) end_span
      | _ ->
          let hint =
            match S.removed_keyword tok.Token.lexeme with
            | Some h -> h
            | None -> ""
          in
          S.error st ~code:"E0115" tok.Token.span hint;
          ignore (S.advance st);
          S.synchronise st;
          finish Ast.Item_invalid tok.Token.span)
  | Token.Ident -> (
      match S.peek2_kind st with
      | Token.Punct (Token.Eq | Token.Colon) ->
          let binding, end_span = parse_bare_declaration ps st vis tok in
          finish (Ast.Item_binding binding) end_span
      | Token.Punct Token.LBrace ->
          (* Destructuring [Point { x, y } = p] at item level needs
             [const]/[var]; bare patterns only reassign. *)
          let binding, end_span =
            parse_bare_pattern_declaration ps st vis tok
          in
          finish (Ast.Item_binding binding) end_span
      | _ ->
          S.error st ~code:"E0113" tok.Token.span
            "statements cannot live at the top level of a file. Put this \
             inside a function, for example `fn main() { ... }`";
          ignore (ps.S.p_expr st 0);
          S.synchronise st;
          finish Ast.Item_invalid tok.Token.span)
  | Token.Punct Token.LBracket ->
      let binding, end_span = parse_bare_pattern_declaration ps st vis tok in
      finish (Ast.Item_binding binding) end_span
  | Token.Eof -> finish Ast.Item_invalid tok.Token.span
  | Token.Punct Token.LParen when S.peek2_kind st = Token.Punct Token.Star ->
      S.error st ~code:"E0101" tok.Token.span
        "`(* ... *)` is not a comment in VA. Use `//` for a line comment or \
         `/* ... */` for a block comment";
      let rec skip_comment () =
        match (S.peek_kind st, S.peek2_kind st) with
        | Token.Eof, _ -> ()
        | Token.Punct Token.Star, Token.Punct Token.RParen ->
            ignore (S.advance st);
            ignore (S.advance st)
        | Token.Newline, _ -> ()
        | _ ->
            ignore (S.advance st);
            skip_comment ()
      in
      skip_comment ();
      S.synchronise st;
      finish Ast.Item_invalid tok.Token.span
  | _ ->
      S.error st ~code:"E0113" tok.Token.span
        (Printf.sprintf
           "expected a declaration here (a function, type, or binding), found \
            %s. Statements belong inside a function, for example `fn main() { \
            ... }`"
           (S.describe tok));
      ignore (S.advance st);
      S.synchronise st;
      finish Ast.Item_invalid tok.Token.span

and parse_variants ps st =
  let rec go acc =
    S.skip_newlines st;
    let docs, attrs = collect_docs_attrs ps st in
    S.skip_newlines st;
    if S.at_punct st Token.RBrace || S.at_eof st then List.rev acc
    else
      let before = S.position st in
      let start = (S.peek st).Token.span in
      let vname = S.expect_ident st "an enum variant name" in
      if S.position st = before then ignore (S.advance st);
      S.skip_newlines st;
      let vpayload, vdiscriminant =
        if S.at_punct st Token.LParen then (
          ignore (S.advance st);
          let fields = parse_payload_fields ps st in
          S.skip_newlines st;
          ignore (S.expect_punct st Token.RParen "`)` after variant payload");
          (fields, None))
        else if S.eat_punct st Token.Eq then (
          S.skip_newlines st;
          ([], Some (ps.S.p_expr st 0)))
        else ([], None)
      in
      let end_span =
        match vdiscriminant with
        | Some e -> e.Ast.espan
        | None -> vname.Ast.nspan
      in
      let variant =
        {
          Ast.vname;
          vpayload;
          vdiscriminant;
          vattrs = attrs;
          vdocs = docs;
          vspan = S.span_join start end_span;
        }
      in
      S.skip_newlines st;
      ignore (S.eat_punct st Token.Comma);
      go (variant :: acc)
  in
  go []

and parse_payload_fields ps st =
  let rec go acc =
    S.skip_newlines st;
    let docs, attrs = collect_docs_attrs ps st in
    S.skip_newlines st;
    match S.peek_kind st with
    | Token.Punct Token.RParen | Token.Eof -> List.rev acc
    | Token.Ident ->
        let start = (S.peek st).Token.span in
        let fname = S.expect_ident st "a payload field name" in
        let foptional = S.eat_punct st Token.Question in
        let fty =
          if S.expect_punct st Token.Colon "`:` after payload field name" then (
            S.skip_newlines st;
            ps.S.p_type st)
          else
            (* [Some(T)] positional payloads are not VA syntax; do not consume
             the closing delimiters as a type or recovery loops forever. *)
            { Ast.tdesc = Ast.Ty_invalid; tspan = fname.Ast.nspan }
        in
        let field =
          {
            Ast.fname;
            fvis = Ast.Private;
            foptional;
            fty;
            fattrs = attrs;
            fdocs = docs;
            fspan = S.span_join start fty.Ast.tspan;
          }
        in
        S.skip_newlines st;
        ignore (S.eat_punct st Token.Comma);
        go (field :: acc)
    | _ ->
        S.error_here st ~code:"E0108"
          (Printf.sprintf "expected a payload field name, found %s"
             (S.describe (S.peek st)));
        ignore (S.advance st);
        go acc
  in
  go []

let parse_file_items ps st =
  let rec go acc =
    S.skip_newlines st;
    if S.at_eof st then List.rev acc
    else
      let before = S.position st in
      let item = parse_item ps st in
      (* Progress guarantee against recovery loops. *)
      if S.position st = before then ignore (S.advance st);
      (match S.peek_kind st with
      | Token.Newline | Token.Eof -> ()
      | _ ->
          if S.prev_kind st <> Token.Punct Token.RBrace then (
            S.error_here st ~code:"E0112"
              (Printf.sprintf "expected end of line after declaration, found %s"
                 (S.describe (S.peek st)));
            S.synchronise st));
      go (item :: acc)
  in
  go []
