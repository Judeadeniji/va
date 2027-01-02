open Typeck_generic_state
module Ast = Va_syntax.Ast

(* A substitution argument can itself be a written applied type
   ([Arena(collections.List(i32))] binds [T] to the written
   [collections.List(i32)] when the finisher method is inferred from
   the receiver). Inserting it raw leaves an uninstantiated applied
   type for the checker, so transform it like any written type.
   [seen] guards cyclic substitutions ([T] bound to a type mentioning
   [T] again inside a generic body), which stay in written form. *)
let rec transform_ty_seen seen ops st depth (subst : subst) (ty : Ast.ty) :
    Ast.ty =
  let mk desc = { Ast.tdesc = desc; tspan = ty.tspan } in
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> (
      match List.assoc_opt id.name subst with
      | Some arg ->
          if List.mem id.name seen then arg
          else transform_ty_seen (id.name :: seen) ops st depth subst arg
      | None ->
          let names = qualify_path st [ id.name ] in
          if names = [ id.name ] then ty
          else mk (Ast.Ty_name (List.map (fun n -> ident n ty.tspan) names)))
  | Ast.Ty_name path ->
      let names = List.map (fun i -> i.Ast.name) path in
      let qualified = qualify_path st names in
      if qualified = names then ty
      else mk (Ast.Ty_name (List.map (fun n -> ident n ty.tspan) qualified))
  | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid -> ty
  | Ast.Ty_optional t ->
      mk (Ast.Ty_optional (transform_ty_seen seen ops st depth subst t))
  | Ast.Ty_pointer t ->
      mk (Ast.Ty_pointer (transform_ty_seen seen ops st depth subst t))
  | Ast.Ty_many_pointer t ->
      mk (Ast.Ty_many_pointer (transform_ty_seen seen ops st depth subst t))
  | Ast.Ty_sentinel_pointer (sentinel, t) ->
      mk
        (Ast.Ty_sentinel_pointer
           ( Option.map (ops.expr st depth subst []) sentinel,
             transform_ty_seen seen ops st depth subst t ))
  | Ast.Ty_slice (is_const, t) ->
      mk (Ast.Ty_slice (is_const, transform_ty_seen seen ops st depth subst t))
  | Ast.Ty_array (len, t) ->
      mk
        (Ast.Ty_array
           ( ops.expr st depth subst [] len,
             transform_ty_seen seen ops st depth subst t ))
  | Ast.Ty_tuple ts ->
      mk
        (Ast.Ty_tuple (List.map (transform_ty_seen seen ops st depth subst) ts))
  | Ast.Ty_record fields ->
      mk
        (Ast.Ty_record
           (List.map (transform_field_seen seen ops st depth subst) fields))
  | Ast.Ty_fn sig_ ->
      mk (Ast.Ty_fn (transform_sig_seen seen ops st depth subst sig_))
  | Ast.Ty_union ts ->
      mk
        (Ast.Ty_union (List.map (transform_ty_seen seen ops st depth subst) ts))
  | Ast.Ty_applied (path, args) -> (
      let args = List.map (transform_ty_seen seen ops st depth subst) args in
      let names = List.map (fun i -> i.Ast.name) path in
      match template_of_path st names with
      | Some t when t.tret_type -> ops.instantiate_type st depth t args ty.tspan
      | Some t ->
          error st ty.tspan
            ("`" ^ t.tdisplay
           ^ "` is a function, not a type function: it does not return `type`, \
              so `" ^ t.tdisplay ^ "(...)` cannot be used as a type");
          ty
      | None ->
          let qualified = qualify_path st names in
          mk
            (Ast.Ty_applied
               (List.map (fun n -> ident n ty.tspan) qualified, args)))

and transform_field_seen seen ops st depth subst (f : Ast.field) : Ast.field =
  { f with Ast.fty = transform_ty_seen seen ops st depth subst f.fty }

and transform_param_seen seen ops st depth subst (p : Ast.param) : Ast.param =
  {
    p with
    Ast.pty = Option.map (transform_ty_seen seen ops st depth subst) p.pty;
    pdesc =
      (match p.pdesc with
      | Ast.Param_pattern pat ->
          Ast.Param_pattern (transform_pattern_seen seen ops st depth subst pat)
      | Ast.Param_name _ | Ast.Param_variadic -> p.pdesc);
  }

and transform_sig_seen seen ops st depth subst (sig_ : Ast.fn_sig) : Ast.fn_sig
    =
  if type_params_of sig_ <> [] then
    error st
      (match sig_.params with p :: _ -> p.pspan | [] -> Va_base.Span.dummy)
      "a function type cannot take a `T: type` parameter. Type functions must \
       be named declarations, for example `fn max(T: type, a: T, b: T): T`";
  {
    sig_ with
    Ast.params =
      List.map (transform_param_seen seen ops st depth subst) sig_.params;
    ret = Option.map (transform_ty_seen seen ops st depth subst) sig_.ret;
  }

and transform_pattern_seen seen ops st depth subst (pat : Ast.pattern) :
    Ast.pattern =
  let desc =
    match pat.pat_desc with
    | Ast.Pat_tuple pats ->
        Ast.Pat_tuple
          (List.map (transform_pattern_seen seen ops st depth subst) pats)
    | Ast.Pat_record (path, fields) ->
        let path =
          match path with
          | [ id ] -> (
              match List.assoc_opt id.name st.aliases with
              | Some { Ast.tdesc = Ast.Ty_name [ target ]; _ } -> [ target ]
              | _ ->
                  List.map
                    (fun n -> ident n pat.pat_span)
                    (qualify_path st [ id.name ]))
          | _ ->
              List.map
                (fun n -> ident n pat.pat_span)
                (qualify_path st (List.map (fun i -> i.Ast.name) path))
        in
        Ast.Pat_record
          ( path,
            List.map
              (fun (id, sub) ->
                ( id,
                  Option.map
                    (transform_pattern_seen seen ops st depth subst)
                    sub ))
              fields )
    | Ast.Pat_range (lo, hi, incl) ->
        Ast.Pat_range
          (ops.expr st depth subst [] lo, ops.expr st depth subst [] hi, incl)
    | Ast.Pat_type ty ->
        Ast.Pat_type (transform_ty_seen seen ops st depth subst ty)
    | Ast.Pat_path path ->
        Ast.Pat_path
          (List.map
             (fun n -> ident n pat.pat_span)
             (qualify_path st (List.map (fun i -> i.Ast.name) path)))
    | Ast.Pat_wildcard | Ast.Pat_name _ | Ast.Pat_literal _ | Ast.Pat_invalid ->
        pat.pat_desc
  in
  { pat with Ast.pat_desc = desc }

let transform_ty ops st depth subst ty =
  transform_ty_seen [] ops st depth subst ty

let transform_field ops st depth subst f =
  transform_field_seen [] ops st depth subst f

let transform_sig ops st depth subst g =
  transform_sig_seen [] ops st depth subst g

let transform_pattern ops st depth subst p =
  transform_pattern_seen [] ops st depth subst p
