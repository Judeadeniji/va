open Va_base
module D = Format_doc

let ( ^^ ) = D.( ^^ )

module T = Format_trivia

let item_start (item : Ast.item) =
  List.fold_left min item.Ast.ispan.Span.start_off
    (List.map (fun d -> d.Ast.dspan.Span.start_off) item.Ast.idocs
    @ List.map (fun a -> a.Ast.aspan.Span.start_off) item.Ast.iattrs)

let variant_end (variant : Ast.variant) =
  let payload_ends =
    List.map
      (fun (f : Ast.field) -> f.Ast.fspan.Span.end_off)
      variant.Ast.vpayload
  in
  let discriminant_ends =
    match variant.Ast.vdiscriminant with
    | Some e -> [ e.Ast.espan.Span.end_off ]
    | None -> []
  in
  List.fold_left max variant.Ast.vspan.Span.end_off
    (payload_ends @ discriminant_ends)

let item_end (item : Ast.item) =
  match item.Ast.idesc with
  | Ast.Item_fn { fsig; fbody; fname; _ } -> (
      match fbody with
      | Some body -> body.Ast.bspan.Span.end_off
      | None -> (
          match fsig.Ast.ret with
          | Some t -> t.Ast.tspan.Span.end_off
          | None ->
              List.fold_left max fname.Ast.nspan.Span.end_off
                (List.map
                   (fun param -> param.Ast.pspan.Span.end_off)
                   fsig.Ast.params)))
  | Ast.Item_struct _ | Ast.Item_enum _ -> item.Ast.ispan.Span.end_off
  | Ast.Item_type_alias { tty; _ } -> tty.Ast.tspan.Span.end_off
  | Ast.Item_binding binding -> (
      match binding.Ast.binit with
      | Some e -> e.Ast.espan.Span.end_off
      | None -> (
          match binding.Ast.bty with
          | Some t -> t.Ast.tspan.Span.end_off
          | None -> binding.Ast.bpattern.Ast.pat_span.Span.end_off))
  | Ast.Item_test { test_body; _ } -> test_body.Ast.bspan.Span.end_off
  | Ast.Item_comptime (_, e) -> e.Ast.espan.Span.end_off
  | Ast.Item_invalid -> item.Ast.ispan.Span.end_off

let binding p st (binding : Ast.binding) =
  let kind =
    match binding.Ast.bkind with
    | Ast.Bind_const -> D.text "const "
    | Ast.Bind_comptime_const -> D.text "comptime const "
    | Ast.Bind_var -> D.text "var "
  in
  Format_type.visibility binding.Ast.bvis
  ^^ kind
  ^^ Format_type.pattern p st binding.Ast.bpattern
  ^^ (match binding.Ast.bty with
    | Some t -> D.text ": " ^^ p.T.ty st ~ctx:T.Ty_top t
    | None -> D.empty)
  ^^
  match binding.Ast.binit with
  | Some e -> D.text " = " ^^ p.T.expr st ~ctx:0 e
  | None -> (
      match binding.Ast.bkind with
      | Ast.Bind_var -> D.empty
      | Ast.Bind_const | Ast.Bind_comptime_const -> raise T.Unrepresentable)

let variant p st (variant : Ast.variant) =
  Format_type.docs_attrs p st ~upto:variant.Ast.vspan.Span.start_off
    variant.Ast.vattrs
  ^^ T.inline_before st variant.Ast.vname.Ast.nspan.Span.start_off
  ^^ D.text variant.Ast.vname.Ast.name
  ^^ (match variant.Ast.vpayload with
    | [] ->
        let rec has_parens i =
          match T.char_at st i with
          | Some (' ' | '\t' | '\n' | '\r') -> has_parens (i + 1)
          | Some '(' -> true
          | _ -> false
        in
        if
          Option.is_none variant.Ast.vdiscriminant
          && has_parens variant.Ast.vname.Ast.nspan.Span.end_off
        then
          T.comma_list st ~open_:"(" ~close:")" ~pad:false
            ~after_off:variant.Ast.vname.Ast.nspan.Span.end_off ~close_char:')'
            []
        else D.empty
    | fields ->
        T.comma_list st ~open_:"(" ~close:")" ~pad:false
          ~after_off:variant.Ast.vname.Ast.nspan.Span.end_off ~close_char:')'
          (List.map (Format_type.field_elem p st) fields))
  ^^ (match variant.Ast.vdiscriminant with
    | Some e -> D.text " = " ^^ p.T.expr st ~ctx:0 e
    | None -> D.empty)
  ^^ D.text ","

let variant_elem p st (v : Ast.variant) =
  let start =
    List.fold_left min v.Ast.vspan.Span.start_off
      (List.map (fun d -> d.Ast.dspan.Span.start_off) v.Ast.vdocs
      @ List.map (fun a -> a.Ast.aspan.Span.start_off) v.Ast.vattrs)
  in
  { T.start; end_ = variant_end v; build = (fun () -> variant p st v) }

let rec braced_seq st ~close_off elems =
  D.defer (fun () -> braced_seq_now st ~close_off elems)

and braced_seq_now st ~close_off elems =
  match elems with
  | [] when not (T.has_comment_before st close_off) -> D.text " {}"
  | _ ->
      D.text " {"
      ^^ D.indent (D.hardline ^^ T.seq st ~close_off elems)
      ^^ D.hardline ^^ D.text "}"

(* Owner head with binders: [Pair(Box(T: type), i32)] round-trips.
   Concrete subtrees go through the ordinary type printer. *)
let rec owner_ty p st binders value_binders (ty : Ast.ty) =
  match ty.Ast.tdesc with
  | Ast.Ty_name [ id ] when List.mem id.Ast.name (Ast.binder_names binders) ->
      D.text (id.Ast.name ^ ": type")
  | Ast.Ty_name [ id ]
    when List.exists (fun (v, _) -> v.Ast.name = id.Ast.name) value_binders ->
      let annotation =
        snd (List.find (fun (v, _) -> v.Ast.name = id.Ast.name) value_binders)
      in
      D.text (id.Ast.name ^ ": ") ^^ p.T.ty st ~ctx:T.Ty_top annotation
  | Ast.Ty_applied (path, args) ->
      D.text (String.concat "." (List.map (fun id -> id.Ast.name) path))
      ^^ D.text "("
      ^^ D.concat
           (List.mapi
              (fun i arg ->
                (if i = 0 then D.empty else D.text ", ")
                ^^ owner_ty p st binders value_binders arg)
              args)
      ^^ D.text ")"
  | _ -> p.T.ty st ~ctx:T.Ty_top ty

let item p st (item : Ast.item) =
  let docs =
    Format_type.docs_attrs p st ~upto:item.Ast.ispan.Span.start_off
      item.Ast.iattrs
  in
  let body =
    match item.Ast.idesc with
    | Ast.Item_fn
        {
          fname;
          fowner;
          fowner_binders;
          fowner_value_binders;
          funsafe;
          fvis;
          fsig;
          fextern;
          fbody;
        } -> (
        let head =
          Format_type.visibility fvis
          ^^ (match fextern with
            | Some linkage -> D.text ("extern " ^ linkage ^ " ")
            | None -> D.empty)
          ^^ (if funsafe then D.text "unsafe " else D.empty)
          ^^ D.text "fn "
          ^^ (match fowner with
            | Some owner ->
                owner_ty p st fowner_binders fowner_value_binders owner
                ^^ D.text "."
            | None -> D.empty)
          ^^ T.inline_before st fname.Ast.nspan.Span.start_off
          ^^ D.text fname.Ast.name
          ^^ Format_type.fn_sig p st ~after_off:fname.Ast.nspan.Span.end_off
               fsig
        in
        match (fextern, fbody) with
        | _, Some body -> head ^^ D.text " " ^^ p.T.block st ~force:true body
        | Some _, None -> head
        | None, None -> raise T.Unrepresentable)
    | Ast.Item_struct { sname; svis; sfields } ->
        Format_type.visibility svis
        ^^ D.text "struct "
        ^^ T.inline_before st sname.Ast.nspan.Span.start_off
        ^^ D.text sname.Ast.name
        ^^ braced_seq st ~close_off:item.Ast.ispan.Span.end_off
             (List.map (Format_type.field_elem p st) sfields)
    | Ast.Item_enum { ename; evis; ebacking; eerror; evariants } ->
        Format_type.visibility evis
        ^^ D.text (if eerror then "enum(error) " else "enum ")
        ^^ T.inline_before st ename.Ast.nspan.Span.start_off
        ^^ D.text ename.Ast.name
        ^^ (match ebacking with
          | Some t -> D.text ": " ^^ p.T.ty st ~ctx:T.Ty_top t
          | None -> D.empty)
        ^^ braced_seq st ~close_off:item.Ast.ispan.Span.end_off
             (List.map (variant_elem p st) evariants)
    | Ast.Item_type_alias { tname; tvis; tty } ->
        Format_type.visibility tvis
        ^^ D.text "type "
        ^^ T.inline_before st tname.Ast.nspan.Span.start_off
        ^^ D.text tname.Ast.name ^^ D.text " = "
        ^^ p.T.ty st ~ctx:T.Ty_top tty
    | Ast.Item_binding b -> binding p st b
    | Ast.Item_test { test_name; test_bench; test_vis; test_body } ->
        Format_type.visibility test_vis
        ^^ D.text (if test_bench then "bench " else "test ")
        ^^ Format_type.literal test_name
        ^^ D.text " "
        ^^ p.T.block st ~force:true test_body
    | Ast.Item_comptime (vis, e) ->
        Format_type.visibility vis ^^ p.T.expr st ~ctx:0 e
    | Ast.Item_invalid -> raise T.Unrepresentable
  in
  docs ^^ body

let item_elem p st (it : Ast.item) =
  {
    T.start = item_start it;
    end_ = item_end it;
    build = (fun () -> item p st it);
  }
