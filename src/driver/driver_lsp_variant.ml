module A = Va_syntax.Ast
open Driver_lsp_decl

(* Enum, error-enum, variant, and field declarations for hover,
   symbols, completion, and signature help. A variant's detail is its
   qualified signature, [Color.Green] or [Shape.Circle(radius: f64)],
   so hover at a declaration, a qualified use, a shorthand use, and a
   switch pattern all read the same. The note under it names the
   parent and the discriminant VA assigns: declaration order from 0,
   unless a variant writes its own value, in which case following
   variants count on from there. Error-enum variants carry no payload
   in VA, so their signature is the qualified name alone. *)

let field_decl ~uri ~parent_pub ?parent ?note (f : A.field) =
  let note =
    match (note, parent) with
    | Some note, _ -> note
    | None, Some parent -> "Field of `" ^ parent ^ "`."
    | None, None -> ""
  in
  make ~uri ~kind:KField ~name:f.fname.name ~span:f.fname.nspan ~full:f.fspan
    ~detail:(f.fname.name ^ ": " ^ render_ty f.fty)
    ~note ~doc:(clean_doc f.fdocs)
    ~pub:(parent_pub && is_pub f.fvis)
    ~annotated:true ?ty:(type_path f.fty) ?parent ()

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

let variant_decl ~uri ~parent_pub ~parent ~error ~discriminant (v : A.variant) =
  let qualified = parent ^ "." ^ v.vname.name in
  let params = payload_params v in
  let detail =
    match params with
    | [] -> qualified
    | _ -> qualified ^ "(" ^ String.concat ", " params ^ ")"
  in
  let parent_form =
    if error then "enum(error) " ^ parent else "enum " ^ parent
  in
  make ~uri ~kind:KVariant ~name:v.vname.name ~span:v.vname.nspan ~full:v.vspan
    ~detail
    ~note:
      ("Variant of `" ^ parent_form ^ "`. Discriminant " ^ discriminant ^ ".")
    ~doc:(clean_doc v.vdocs) ~pub:parent_pub ~params
    ~children:
      (List.map
         (field_decl ~uri ~parent_pub ~parent:qualified
            ~note:("Payload field of `" ^ qualified ^ "`."))
         v.vpayload)
    ~ty:[ parent ] ~parent ()

let enum_decl ~uri ~doc ~full ~name ~vis ~backing ~error ~variants =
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
                | Some value -> (string_of_int value, Some (value + 1))
                | None ->
                    ("`" ^ Driver_lsp_render.render_const_expr expr ^ "`", None)
                )
            | None -> (
                match next with
                | Some value -> (string_of_int value, Some (value + 1))
                | None -> ("counted from the written value above", None))
          in
          ( next,
            variant_decl ~uri ~parent_pub:pub ~parent:name.A.name ~error
              ~discriminant v
            :: acc ))
        (Some 0, []) variants
    in
    List.rev children
  in
  let note =
    match variants with
    | [] -> ""
    | _ ->
        "Variants: "
        ^ String.concat ", "
            (List.map
               (fun (v : A.variant) -> "`" ^ v.vname.name ^ "`")
               variants)
        ^ "."
  in
  make ~uri ~kind:KEnum ~name:name.A.name ~span:name.A.nspan ~full ~detail ~note
    ~doc ~pub ~children ()
