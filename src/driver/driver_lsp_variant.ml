module A = Va_syntax.Ast
open Driver_lsp_decl

(* Enum, error-enum, variant, and field declarations for hover,
   symbols, completion, and signature help. A variant's detail is its
   qualified signature, [Color.Green] or [Shape.Circle(radius: f64)],
   for symbols and completion. Its hover form is terse binding style
   plus the value VA assigns, [Green: Color = 5] or
   [Circle(radius: f64): Shape = 0], the same at a declaration, a
   qualified use, a shorthand use, and a switch pattern, with the doc
   comment below and nothing else. Discriminants count from 0 in
   declaration order, unless a variant writes its own value, in which
   case following variants count on from there; a value the editor
   cannot compute is left out rather than guessed. Error-enum
   variants carry no payload in VA. *)

let field_decl ~uri ~parent_pub ?parent (f : A.field) =
  make ~uri ~kind:KField ~name:f.fname.name ~span:f.fname.nspan ~full:f.fspan
    ~detail:(f.fname.name ^ ": " ^ render_ty f.fty)
    ~doc:(clean_doc f.fdocs)
    ~pub:(parent_pub && is_pub f.fvis)
    ~pkg:(is_pkg f.fvis) ~annotated:true ?ty:(type_path f.fty) ?parent ()

let payload_params (v : A.variant) =
  List.map
    (fun (f : A.field) ->
      f.fname.name ^ (if f.foptional then "?" else "") ^ ": " ^ render_ty f.fty)
    v.vpayload

(* The integer a discriminant expression writes, when it is a plain
   literal. Anything else renders as written and the variants after
   it have no number the editor can honestly show. *)
let literal_value (e : A.expr) =
  let parse text =
    let text = String.concat "" (String.split_on_char '_' text) in
    int_of_string_opt text
  in
  match e.edesc with
  | A.Expr_literal lit -> parse lit.ltext
  | A.Expr_unary (A.Neg, { A.edesc = A.Expr_literal lit; _ }) ->
      Option.map (fun n -> -n) (parse lit.ltext)
  | _ -> None

let variant_decl ~uri ~parent_pub ~parent ~discriminant (v : A.variant) =
  let qualified = parent ^ "." ^ v.vname.name in
  let params = payload_params v in
  let detail =
    match params with
    | [] -> qualified
    | _ -> qualified ^ "(" ^ String.concat ", " params ^ ")"
  in
  let hover =
    (match params with
      | [] -> v.vname.name
      | _ -> v.vname.name ^ "(" ^ String.concat ", " params ^ ")")
    ^ ": " ^ parent
    ^ match discriminant with Some value -> " = " ^ value | None -> ""
  in
  make ~uri ~kind:KVariant ~name:v.vname.name ~span:v.vname.nspan ~full:v.vspan
    ~detail ~hover ~doc:(clean_doc v.vdocs) ~pub:parent_pub ~params
    ~children:
      (List.map (field_decl ~uri ~parent_pub ~parent:qualified) v.vpayload)
    ~ty:[ parent ] ~parent ()

let enum_decl ~uri ~doc ~full ~name ~vis ~backing ~error ~variants
    ?(must_consume = []) () =
  let pub = is_pub vis in
  let detail =
    (if error then "enum(error) " else "enum ")
    ^ name.A.name
    ^ match backing with Some ty -> " : " ^ render_ty ty | None -> ""
  in
  let children =
    let _, children =
      List.fold_left
        (fun (next, acc) (v : A.variant) ->
          let discriminant, next =
            match v.vdiscriminant with
            | Some expr -> (
                match literal_value expr with
                | Some value -> (Some (string_of_int value), Some (value + 1))
                | None -> (Some (Driver_lsp_render.render_const_expr expr), None)
                )
            | None -> (
                match next with
                | Some value -> (Some (string_of_int value), Some (value + 1))
                | None -> (None, None))
          in
          ( next,
            variant_decl ~uri ~parent_pub:pub ~parent:name.A.name ~discriminant
              v
            :: acc ))
        (Some 0, []) variants
    in
    List.rev children
  in
  let hover =
    let shown, rest =
      let rec take n = function
        | [] -> ([], [])
        | x :: xs ->
            if n <= 0 then ([], x :: xs)
            else
              let shown, rest = take (n - 1) xs in
              (x :: shown, rest)
      in
      take 12 children
    in
    detail ^ " {\n"
    ^ String.concat ""
        (List.map
           (fun child ->
             "    "
             ^ String.sub child.ddetail
                 (String.length name.A.name + 1)
                 (String.length child.ddetail - String.length name.A.name - 1)
             ^ ",\n")
           shown)
    ^ (match rest with
      | [] -> ""
      | _ ->
          "    // ... " ^ string_of_int (List.length rest) ^ " more variants\n")
    ^ "}"
  in
  make ~uri ~kind:KEnum ~name:name.A.name ~span:name.A.nspan ~full ~detail
    ~hover ~doc ~pub ~children ~must_consume ()
