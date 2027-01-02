open Va_base
module D = Format_doc

let ( ^^ ) = D.( ^^ )

module T = Format_trivia

let visibility = function Ast.Private -> D.empty | Ast.Pub -> D.text "pub "

let path idents =
  D.text (String.concat "." (List.map (fun id -> id.Ast.name) idents))

let literal (lit : Ast.literal) =
  match lit.Ast.lkind with
  | Ast.Lit_int | Ast.Lit_float | Ast.Lit_string | Ast.Lit_raw_string
  | Ast.Lit_fenced_string | Ast.Lit_char | Ast.Lit_bool ->
      D.text lit.Ast.ltext

let attribute p st (attr : Ast.attribute) =
  let has_parens =
    let rec scan i =
      match T.char_at st i with
      | Some (' ' | '\t' | '\n' | '\r') -> scan (i + 1)
      | Some '(' -> true
      | _ -> false
    in
    scan attr.Ast.aname.Ast.nspan.Span.end_off
  in
  let entries =
    List.map
      (fun e ->
        {
          T.start = e.Ast.espan.Span.start_off;
          end_ = e.Ast.espan.Span.end_off;
          build = (fun () -> p.T.expr st ~ctx:0 e);
        })
      attr.Ast.aargs
    @ List.map
        (fun (key, e) ->
          {
            T.start = key.Ast.nspan.Span.start_off;
            end_ = e.Ast.espan.Span.end_off;
            build =
              (fun () -> D.text (key.Ast.name ^ " = ") ^^ p.T.expr st ~ctx:0 e);
          })
        attr.Ast.anamed
  in
  let args =
    match entries with
    | [] ->
        if has_parens then
          T.comma_list st ~open_:"(" ~close:")" ~pad:false
            ~after_off:attr.Ast.aname.Ast.nspan.Span.end_off ~close_char:')' []
        else D.empty
    | _ ->
        T.comma_list st ~open_:"(" ~close:")" ~pad:false
          ~after_off:attr.Ast.aname.Ast.nspan.Span.end_off ~close_char:')'
          entries
  in
  D.text "#["
  ^^ T.inline_before st attr.Ast.aname.Ast.nspan.Span.start_off
  ^^ D.text attr.Ast.aname.Ast.name
  ^^ args ^^ D.text "]"

let rec docs_attrs p st ~upto attrs =
  D.defer (fun () -> docs_attrs_now p st ~upto attrs)

and docs_attrs_now p st ~upto attrs =
  (* Blank lines between doc blocks, attributes, and the declaration
     are preserved: at the top of a file the blank line after a doc
     block is what makes it a module doc instead of the first
     declaration's doc, so deleting it would silently reattach the
     documentation. Elsewhere the blank is the author's paragraph
     separation and round-trips the same way. *)
  let rec go attrs prev_end acc =
    let sep start =
      match prev_end with
      | Some prev when T.blank_between st prev start -> D.blankline
      | _ -> D.empty
    in
    let next_comment = T.peek_comment st in
    match (attrs, next_comment) with
    | attr :: rest, Some c
      when c.T.start < upto && c.T.start < attr.Ast.aspan.Span.start_off ->
        ignore (T.take_before st (c.T.start + 1));
        go attrs (Some c.T.end_)
          ((sep c.T.start ^^ D.text c.T.text ^^ D.hardline) :: acc)
    | attr :: rest, _ ->
        go rest (Some attr.Ast.aspan.Span.end_off)
          ((sep attr.Ast.aspan.Span.start_off
           ^^ D.force (attribute p st attr)
           ^^ D.hardline)
          :: acc)
    | [], Some c when c.T.start < upto ->
        ignore (T.take_before st (c.T.start + 1));
        go [] (Some c.T.end_)
          ((sep c.T.start ^^ D.text c.T.text ^^ D.hardline) :: acc)
    | [], _ -> D.concat (List.rev (sep upto :: acc))
  in
  go attrs None []

let rec ty p st ~ctx (t : Ast.ty) =
  let inner = ty_desc p st ~ctx t in
  T.inline_before st t.Ast.tspan.Span.start_off ^^ inner

and ty_desc p st ~ctx (t : Ast.ty) =
  let paren doc = D.text "(" ^^ doc ^^ D.text ")" in
  match t.Ast.tdesc with
  | Ast.Ty_name idents -> path idents
  | Ast.Ty_error -> D.text "error"
  | Ast.Ty_null -> D.text "null"
  | Ast.Ty_literal lit -> literal lit
  | Ast.Ty_optional inner -> prefix p st "?" inner
  | Ast.Ty_pointer inner -> prefix p st "*" inner
  | Ast.Ty_many_pointer inner -> prefix p st "[*]" inner
  | Ast.Ty_slice (is_const, inner) ->
      prefix p st (if is_const then "[]const " else "[]") inner
  | Ast.Ty_sentinel_pointer (sentinel, inner) ->
      let sentinel_doc =
        match sentinel with
        | Some e -> p.T.expr st ~ctx:0 e
        | None -> raise T.Unrepresentable
      in
      D.text "[*:" ^^ sentinel_doc ^^ D.text "]"
      ^^ ty p st ~ctx:T.Ty_prefix inner
  | Ast.Ty_array (len, inner) ->
      D.text "[" ^^ p.T.expr st ~ctx:0 len ^^ D.text "]"
      ^^ ty p st ~ctx:T.Ty_prefix inner
  | Ast.Ty_tuple elems -> (
      match elems with
      | [] -> raise T.Unrepresentable
      | _ ->
          let open_, close, close_char =
            match T.char_at st t.Ast.tspan.Span.start_off with
            | Some '(' -> ("(", ")", ')')
            | _ -> ("[", "]", ']')
          in
          T.comma_list st ~open_ ~close ~pad:false
            ~after_off:t.Ast.tspan.Span.start_off ~close_char
            (List.map
               (fun e ->
                 {
                   T.start = e.Ast.tspan.Span.start_off;
                   end_ = e.Ast.tspan.Span.end_off;
                   build = (fun () -> ty p st ~ctx:T.Ty_top e);
                 })
               elems))
  | Ast.Ty_record fields ->
      T.comma_list st ~open_:"{" ~close:"}" ~pad:true
        ~after_off:t.Ast.tspan.Span.start_off ~close_char:'}'
        (List.map (field_elem p st) fields)
  | Ast.Ty_fn sig_ ->
      let doc = fn_type p st ~after_off:t.Ast.tspan.Span.start_off sig_ in
      if ctx = T.Ty_member && Option.is_some sig_.Ast.ret then paren doc
      else doc
  | Ast.Ty_union members -> (
      match members with
      | [] -> raise T.Unrepresentable
      | first :: rest ->
          let doc =
            List.fold_left
              (fun acc member ->
                D.group
                  (acc ^^ D.text " |"
                  ^^ D.indent (D.line ^^ ty p st ~ctx:T.Ty_member member)))
              (ty p st ~ctx:T.Ty_member first)
              rest
          in
          if ctx = T.Ty_top then doc else paren doc)
  | Ast.Ty_applied (idents, args) ->
      path idents
      ^^ T.comma_list st ~open_:"(" ~close:")" ~pad:false
           ~after_off:
             (match List.rev idents with
             | last :: _ -> last.Ast.nspan.Span.end_off
             | [] -> t.Ast.tspan.Span.start_off)
           ~close_char:')'
           (List.map
              (fun e ->
                {
                  T.start = e.Ast.tspan.Span.start_off;
                  end_ = e.Ast.tspan.Span.end_off;
                  build = (fun () -> ty p st ~ctx:T.Ty_top e);
                })
              args)
  | Ast.Ty_invalid -> raise T.Unrepresentable

and prefix p st op (inner : Ast.ty) =
  (* A union or returning fn type under a prefix, or as a union member
     through a prefix, needs parentheses or the [|] would be captured by
     the inner type. *)
  let rec needs_paren (t : Ast.ty) =
    match t.Ast.tdesc with
    | Ast.Ty_union _ -> true
    | Ast.Ty_fn sig_ -> Option.is_some sig_.Ast.ret
    | Ast.Ty_optional inner
    | Ast.Ty_pointer inner
    | Ast.Ty_many_pointer inner
    | Ast.Ty_slice (_, inner) ->
        needs_paren inner
    | Ast.Ty_sentinel_pointer (_, inner) | Ast.Ty_array (_, inner) ->
        needs_paren inner
    | Ast.Ty_name _ | Ast.Ty_error | Ast.Ty_null | Ast.Ty_literal _
    | Ast.Ty_tuple _ | Ast.Ty_record _ | Ast.Ty_applied _ | Ast.Ty_invalid ->
        false
  in
  if needs_paren inner then
    D.text op ^^ D.text "(" ^^ ty p st ~ctx:T.Ty_top inner ^^ D.text ")"
  else D.text op ^^ ty p st ~ctx:T.Ty_prefix inner

and fn_type p st ~after_off (sig_ : Ast.fn_sig) =
  let capture =
    match sig_.Ast.capture with
    | Some id ->
        D.text "["
        ^^ T.inline_before st id.Ast.nspan.Span.start_off
        ^^ D.text id.Ast.name ^^ D.text "]"
    | None -> D.empty
  in
  let after_off =
    match sig_.Ast.capture with
    | Some id -> id.Ast.nspan.Span.end_off
    | None -> after_off
  in
  (match sig_.Ast.extern_linkage with
    | Some linkage -> D.text ("extern " ^ linkage ^ " ")
    | None -> D.empty)
  ^^ D.text "fn" ^^ capture
  ^^ fn_sig p st ~after_off sig_

and fn_sig p st ~after_off (sig_ : Ast.fn_sig) =
  let params =
    T.comma_list st ~open_:"(" ~close:")" ~pad:false ~after_off ~close_char:')'
      (List.map (param_elem p st) sig_.Ast.params)
  in
  let ret =
    match sig_.Ast.ret with
    | Some t -> D.text ": " ^^ ty p st ~ctx:T.Ty_top t
    | None -> D.empty
  in
  params ^^ ret

and param p st (param : Ast.param) =
  let prefix =
    (if param.Ast.pcomptime then D.text "comptime " else D.empty)
    ^^ if param.Ast.prest then D.text "..." else D.empty
  in
  match param.Ast.pdesc with
  | Ast.Param_variadic -> D.text "..."
  | Ast.Param_name id ->
      prefix
      ^^ T.inline_before st id.Ast.nspan.Span.start_off
      ^^ D.text id.Ast.name ^^ param_ty p st param
  | Ast.Param_pattern pat -> prefix ^^ pattern p st pat ^^ param_ty p st param

and param_ty p st (param : Ast.param) =
  match param.Ast.pty with
  | Some t -> D.text ": " ^^ ty p st ~ctx:T.Ty_top t
  | None -> raise T.Unrepresentable

and param_elem p st (prm : Ast.param) =
  {
    T.start = prm.Ast.pspan.Span.start_off;
    end_ = prm.Ast.pspan.Span.end_off;
    build = (fun () -> param p st prm);
  }

and field p st (field : Ast.field) =
  docs_attrs p st ~upto:field.Ast.fspan.Span.start_off field.Ast.fattrs
  ^^ visibility field.Ast.fvis
  ^^ T.inline_before st field.Ast.fname.Ast.nspan.Span.start_off
  ^^ D.text field.Ast.fname.Ast.name
  ^^ (if field.Ast.foptional then D.text "?" else D.empty)
  ^^ D.text ": "
  ^^ ty p st ~ctx:T.Ty_top field.Ast.fty

and field_start (field : Ast.field) =
  let starts =
    field.Ast.fspan.Span.start_off
    :: List.map (fun d -> d.Ast.dspan.Span.start_off) field.Ast.fdocs
    @ List.map (fun a -> a.Ast.aspan.Span.start_off) field.Ast.fattrs
  in
  List.fold_left min max_int starts

and field_elem p st (fld : Ast.field) =
  {
    T.start = field_start fld;
    end_ = fld.Ast.fspan.Span.end_off;
    build = (fun () -> field p st fld);
  }

and pattern p st (pat : Ast.pattern) =
  T.inline_before st pat.Ast.pat_span.Span.start_off ^^ pattern_desc p st pat

and pattern_desc p st (pat : Ast.pattern) =
  match pat.Ast.pat_desc with
  | Ast.Pat_wildcard -> D.text "_"
  | Ast.Pat_name id -> D.text id.Ast.name
  | Ast.Pat_path idents -> path idents
  | Ast.Pat_literal lit -> literal lit
  | Ast.Pat_tuple pats ->
      T.comma_list st ~open_:"[" ~close:"]" ~pad:false
        ~after_off:pat.Ast.pat_span.Span.start_off ~close_char:']'
        (List.map
           (fun sub ->
             {
               T.start = sub.Ast.pat_span.Span.start_off;
               end_ = sub.Ast.pat_span.Span.end_off;
               build = (fun () -> pattern p st sub);
             })
           pats)
  | Ast.Pat_record (idents, fields) ->
      path idents ^^ D.text " "
      ^^ T.comma_list st ~open_:"{" ~close:"}" ~pad:true
           ~after_off:
             (match List.rev idents with
             | last :: _ -> last.Ast.nspan.Span.end_off
             | [] -> pat.Ast.pat_span.Span.start_off)
           ~close_char:'}'
           (List.map
              (fun (name, sub) ->
                {
                  T.start = name.Ast.nspan.Span.start_off;
                  end_ =
                    (match sub with
                    | Some sub -> sub.Ast.pat_span.Span.end_off
                    | None -> name.Ast.nspan.Span.end_off);
                  build =
                    (fun () ->
                      T.inline_before st name.Ast.nspan.Span.start_off
                      ^^ D.text name.Ast.name
                      ^^
                      match sub with
                      | Some sub -> D.text ": " ^^ pattern p st sub
                      | None -> D.empty);
                })
              fields)
  | Ast.Pat_range (lo, hi, inclusive) ->
      D.defer (fun () -> T.with_no_block st (fun () -> p.T.expr st ~ctx:110 lo))
      ^^ D.text (if inclusive then "..=" else "..")
      ^^ D.defer (fun () ->
          T.with_no_block st (fun () -> p.T.expr st ~ctx:110 hi))
  | Ast.Pat_type t -> ty p st ~ctx:T.Ty_top t
  | Ast.Pat_invalid -> raise T.Unrepresentable
