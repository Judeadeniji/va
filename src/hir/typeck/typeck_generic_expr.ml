open Typeck_generic_state
module Ast = Va_syntax.Ast

let rec path_of_expr (e : Ast.expr) : string list option =
  match e.edesc with
  | Ast.Expr_name path -> Some (List.map (fun i -> i.Ast.name) path)
  | Ast.Expr_field (recv, field) ->
      Option.map (fun p -> p @ [ field.name ]) (path_of_expr recv)
  | _ -> None

let rec subst_ty subst (ty : Ast.ty) : Ast.ty =
  let mk desc = { Ast.tdesc = desc; tspan = ty.tspan } in
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> (
      match List.assoc_opt id.name subst with
      | Some substituted -> substituted
      | None -> ty)
  | Ast.Ty_applied (path, args) ->
      mk (Ast.Ty_applied (path, List.map (subst_ty subst) args))
  | Ast.Ty_pointer t -> mk (Ast.Ty_pointer (subst_ty subst t))
  | Ast.Ty_many_pointer t -> mk (Ast.Ty_many_pointer (subst_ty subst t))
  | Ast.Ty_optional t -> mk (Ast.Ty_optional (subst_ty subst t))
  | Ast.Ty_slice (c, t) -> mk (Ast.Ty_slice (c, subst_ty subst t))
  | Ast.Ty_tuple ts -> mk (Ast.Ty_tuple (List.map (subst_ty subst) ts))
  | Ast.Ty_union ts -> mk (Ast.Ty_union (List.map (subst_ty subst) ts))
  | Ast.Ty_fn sig_ ->
      mk
        (Ast.Ty_fn
           {
             sig_ with
             Ast.params =
               List.map
                 (fun (p : Ast.param) ->
                   { p with Ast.pty = Option.map (subst_ty subst) p.pty })
                 sig_.params;
             ret = Option.map (subst_ty subst) sig_.ret;
           })
  | _ -> ty

(* Target-typed member shorthand: [.on_buf(buf)] where the expected
   type is [FixedList(i32)] means [FixedList(i32).on_buf(buf)]. Desugaring to
   the explicit form here, before instantiation, means generic
   methods instantiate and lower exactly as the explicit spelling.
   Optional and error-union expectations unwrap to the payload type;
   aliases resolve to their target. With no expected type the
   shorthand is left for the typechecker diagnostic. *)
let rec shorthand_receiver ops st depth subst (expected : Ast.ty) span :
    Ast.expr option =
  (* Do not run the full type transform on the expected type: it
     mangles applied types to instantiation names, and the explicit
     receiver must keep the written form [List(i32)] so associated
     call resolution instantiates the method template. Only type
     parameters substitute. *)
  let ty =
    match expected.Ast.tdesc with
    | Ast.Ty_name [ id ] -> (
        match List.assoc_opt id.name subst with
        | Some substituted -> substituted
        | None -> expected)
    | _ -> expected
  in
  match ty.Ast.tdesc with
  | Ast.Ty_optional inner -> shorthand_receiver ops st depth subst inner span
  | Ast.Ty_union members -> (
      let successes =
        List.filter
          (fun (m : Ast.ty) ->
            match m.Ast.tdesc with
            | Ast.Ty_error -> false
            | Ast.Ty_name path ->
                let last =
                  match List.rev path with id :: _ -> id.Ast.name | [] -> ""
                in
                not (String.ends_with ~suffix:"Error" last)
            | _ -> true)
          members
      in
      match successes with
      | [ single ] -> shorthand_receiver ops st depth subst single span
      | _ -> None)
  | Ast.Ty_name [ id ] when String.contains id.name '$' ->
      shorthand_receiver ops st depth subst
        { Ast.tdesc = Ast.Ty_name [ ident "x" span; id ]; tspan = span }
        span
      |> Option.map (fun recv ->
          (* Drop the placeholder module segment added above so the
                decoded receiver is the bare owner type. *)
          match recv.Ast.edesc with
          | Ast.Expr_call ({ Ast.edesc = Ast.Expr_name (_ :: owner); _ }, targs)
            ->
              {
                recv with
                Ast.edesc =
                  Ast.Expr_call
                    ({ Ast.edesc = Ast.Expr_name owner; espan = span }, targs);
              }
          | _ -> recv)
  | Ast.Ty_name [ id ] -> (
      match List.assoc_opt id.name st.aliases with
      | Some aliased -> shorthand_receiver ops st depth subst aliased span
      | None ->
          if List.mem_assoc id.name subst then None
          else Some { Ast.edesc = Ast.Expr_name [ id ]; espan = span })
  | Ast.Ty_name path -> (
      (* A local inferred or annotated with an applied type may carry
         the instantiation name [List$<hash>$i32]; reconstruct the
         written receiver [List(i32)] from it. *)
      match List.rev path with
      | last :: rest when String.contains last.Ast.name '$' -> (
          match String.split_on_char '$' last.Ast.name with
          | owner :: encoded ->
              let encoded =
                match encoded with
                | hash :: rest
                  when String.length hash = 8
                       && String.for_all
                            (fun c ->
                              (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
                            hash ->
                    rest
                | _ -> encoded
              in
              let rec decode seg : Ast.ty =
                let strip prefix =
                  if String.starts_with ~prefix seg then
                    Some
                      (String.sub seg (String.length prefix)
                         (String.length seg - String.length prefix))
                  else None
                in
                match strip "opt_" with
                | Some inner ->
                    { Ast.tdesc = Ast.Ty_optional (decode inner); tspan = span }
                | None -> (
                    match strip "ptr_" with
                    | Some inner ->
                        {
                          Ast.tdesc = Ast.Ty_pointer (decode inner);
                          tspan = span;
                        }
                    | None -> (
                        match strip "slice_" with
                        | Some inner ->
                            {
                              Ast.tdesc = Ast.Ty_slice (false, decode inner);
                              tspan = span;
                            }
                        | None -> (
                            match strip "cslice_" with
                            | Some inner ->
                                {
                                  Ast.tdesc = Ast.Ty_slice (true, decode inner);
                                  tspan = span;
                                }
                            | None ->
                                {
                                  Ast.tdesc = Ast.Ty_name [ ident seg span ];
                                  tspan = span;
                                })))
              in
              let owner_path = List.rev rest @ [ ident owner span ] in
              shorthand_receiver ops st depth subst
                {
                  Ast.tdesc =
                    Ast.Ty_applied (owner_path, List.map decode encoded);
                  tspan = span;
                }
                span
          | [] -> Some { Ast.edesc = Ast.Expr_name path; espan = span })
      | _ -> Some { Ast.edesc = Ast.Expr_name path; espan = span })
  | Ast.Ty_applied (path, targs) ->
      Some
        {
          Ast.edesc =
            Ast.Expr_call
              ( { Ast.edesc = Ast.Expr_name path; espan = span },
                List.map
                  (fun t ->
                    let t = ops.ty st depth subst t in
                    {
                      Ast.arg_name = None;
                      arg_spread = false;
                      arg_expr = { Ast.edesc = Ast.Expr_type t; espan = span };
                      arg_span = span;
                    })
                  targs );
          espan = span;
        }
  | _ -> None

let shorthand_owner (ty : Ast.ty) : string option =
  let rec go (ty : Ast.ty) =
    match ty.Ast.tdesc with
    | Ast.Ty_optional inner -> go inner
    | Ast.Ty_union members -> (
        let successes =
          List.filter
            (fun (m : Ast.ty) ->
              match m.Ast.tdesc with
              | Ast.Ty_error -> false
              | Ast.Ty_name path ->
                  let last =
                    match List.rev path with id :: _ -> id.Ast.name | [] -> ""
                  in
                  not (String.ends_with ~suffix:"Error" last)
              | _ -> true)
            members
        in
        match successes with [ single ] -> go single | _ -> None)
    | Ast.Ty_name path | Ast.Ty_applied (path, _) -> (
        match List.rev path with
        | last :: _ ->
            Some
              (match String.split_on_char '$' last.Ast.name with
              | owner :: _ -> owner
              | [] -> last.Ast.name)
        | [] -> None)
    | _ -> None
  in
  go ty

let edit_distance a b =
  let la = String.length a and lb = String.length b in
  let prev = Array.init (lb + 1) Fun.id in
  for i = 1 to la do
    let cur = Array.make (lb + 1) i in
    for j = 1 to lb do
      cur.(j) <-
        min
          (min (prev.(j) + 1) (cur.(j - 1) + 1))
          (prev.(j - 1) + if a.[i - 1] = b.[j - 1] then 0 else 1)
    done;
    Array.blit cur 0 prev 0 (lb + 1)
  done;
  prev.(lb)

let desugar_shorthand ops st depth subst locals expected (id : Ast.ident) args
    span : Ast.expr option =
  match expected with
  | None -> None
  | Some ty -> (
      match shorthand_receiver ops st depth subst ty span with
      | None -> None
      | Some recv -> (
          let owner = shorthand_owner ty in
          let symbol = Option.map (fun owner -> owner ^ "$" ^ id.name) owner in
          let method_sig =
            match symbol with
            | None -> None
            | Some symbol -> (
                match
                  List.find_opt (fun t -> t.tname = symbol) st.templates
                with
                | Some t -> Some t.tsig
                | None ->
                    Option.map
                      (fun (_, sig_, _) -> sig_)
                      (List.find_opt (fun (n, _, _) -> n = symbol) st.fn_decls))
          in
          let is_field =
            match owner with
            | Some owner -> (
                match List.assoc_opt owner st.structs with
                | Some fields ->
                    List.exists
                      (fun (f : Ast.field) -> f.Ast.fname.name = id.name)
                      fields
                | None -> false)
            | None -> false
          in
          let owner_known =
            match owner with
            | Some owner ->
                List.mem_assoc owner st.structs
                || List.exists
                     (fun t ->
                       t.tname = owner
                       || String.starts_with ~prefix:(owner ^ "$") t.tname)
                     st.templates
                || List.exists
                     (fun (n, _, _) ->
                       String.starts_with ~prefix:(owner ^ "$") n)
                     st.fn_decls
            | None -> false
          in
          let expected_name = pretty_ty st ty in
          let fail msg =
            error_code st "E0203" span msg;
            Some { Ast.edesc = Ast.Expr_unreachable; espan = span }
          in
          match method_sig with
          | Some sig_
            when List.exists
                   (fun (p : Ast.param) ->
                     match p.pdesc with
                     | Ast.Param_name pid -> pid.name = "self"
                     | _ -> false)
                   sig_.params ->
              fail
                ("`." ^ id.name ^ "` is an instance method of " ^ expected_name
               ^ ", so shorthand cannot call it without a receiver value. "
               ^ "Write `value." ^ id.name ^ "(...)` on a " ^ expected_name
               ^ " value")
          | Some _ when args = None ->
              fail
                ("`." ^ id.name ^ "` is a method of " ^ expected_name
               ^ ", so it needs a call: write `." ^ id.name ^ "(...)`")
          | Some _ ->
              let field =
                { Ast.edesc = Ast.Expr_field (recv, id); espan = span }
              in
              let explicit =
                match args with
                | None -> field
                | Some args ->
                    { Ast.edesc = Ast.Expr_call (field, args); espan = span }
              in
              Some (ops.expr st depth subst locals explicit)
          | None when is_field ->
              fail
                ("`." ^ id.name ^ "` is a field of " ^ expected_name
               ^ ", not a member shorthand can construct. Write a "
               ^ expected_name
               ^ " value, or read the field from one with                   \
                  `value." ^ id.name ^ "`")
          | None when owner_known && args <> None ->
              let known =
                (match owner with
                  | Some owner ->
                      List.filter_map
                        (fun t ->
                          if String.starts_with ~prefix:(owner ^ "$") t.tname
                          then
                            Some
                              (String.sub t.tname
                                 (String.length owner + 1)
                                 (String.length t.tname - String.length owner
                                - 1))
                          else None)
                        st.templates
                      @ List.filter_map
                          (fun (n, _, _) ->
                            if String.starts_with ~prefix:(owner ^ "$") n then
                              Some
                                (String.sub n
                                   (String.length owner + 1)
                                   (String.length n - String.length owner - 1))
                            else None)
                          st.fn_decls
                  | None -> [])
                |> List.sort_uniq String.compare
              in
              let suggestion =
                known
                |> List.map (fun name -> (edit_distance id.name name, name))
                |> List.sort compare
                |> function
                | (dist, name) :: _ when dist <= 2 -> Some name
                | _ -> None
              in
              fail
                ("`" ^ id.name ^ "` is not a member of " ^ expected_name
                ^
                match suggestion with
                | Some name -> ". Did you mean `." ^ name ^ "`?"
                | None -> ". Check the spelling against the declaration")
          | None ->
              (* Enum and error variants, and members of imported
                 types this pass cannot enumerate: the explicit form
                 resolves or errors in the typechecker. *)
              let field =
                { Ast.edesc = Ast.Expr_field (recv, id); espan = span }
              in
              let explicit =
                match args with
                | None -> field
                | Some args ->
                    { Ast.edesc = Ast.Expr_call (field, args); espan = span }
              in
              Some (ops.expr st depth subst locals explicit)))

(* Type comparison operands: a call to a type function, such as
   [List(i32)] in [T == List(i32)] or as a [switch] scrutinee, denotes
   the type it returns. A name bound to a type, such as [IntList] from
   [const IntList = List(i32)], denotes that type too. Anything else
   is left for the ordinary transform and the typechecker. *)
let type_operand ops st depth subst locals (e : Ast.expr) : Ast.expr option =
  match e.edesc with
  | Ast.Expr_call (callee, args) -> (
      match path_of_expr callee with
      | Some (head :: _ as path) when not (List.mem_assoc head locals) -> (
          match template_of_path st path with
          | Some t when t.tret_type -> (
              match ops.type_args st depth subst t args e.espan with
              | Some targs ->
                  Some
                    {
                      Ast.edesc =
                        Ast.Expr_type
                          (ops.instantiate_type st depth t targs e.espan);
                      espan = e.espan;
                    }
              | None ->
                  Some { Ast.edesc = Ast.Expr_unreachable; espan = e.espan })
          | _ -> None)
      | _ -> None)
  | Ast.Expr_name [ id ]
    when (not (List.mem_assoc id.name locals))
         && not (List.mem_assoc id.name subst) -> (
      match List.assoc_opt id.name st.aliases with
      | Some ty ->
          Some
            {
              Ast.edesc = Ast.Expr_type (ops.ty st depth subst ty);
              espan = e.espan;
            }
      | None -> None)
  | _ -> None

let type_shaped_operand st subst locals (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_type _ -> true
  | Ast.Expr_name [ id ] ->
      List.mem_assoc id.name subst
      || (not (List.mem_assoc id.name locals))
         && (List.mem_assoc id.name st.aliases
            || String.length id.name > 0
               && id.name.[0] >= 'A'
               && id.name.[0] <= 'Z'
            || List.mem id.name
                 [
                   "i8";
                   "i16";
                   "i32";
                   "i64";
                   "isize";
                   "u8";
                   "u16";
                   "u32";
                   "u64";
                   "usize";
                   "f32";
                   "f64";
                   "bool";
                   "char";
                   "str";
                   "void";
                   "type";
                 ])
  | Ast.Expr_name path -> (
      match List.rev path with
      | last :: _ ->
          String.length last.name > 0
          && last.name.[0] >= 'A'
          && last.name.[0] <= 'Z'
      | [] -> false)
  | Ast.Expr_field (_, field) ->
      String.length field.name > 0
      && field.name.[0] >= 'A'
      && field.name.[0] <= 'Z'
  | Ast.Expr_call (callee, _) -> (
      match path_of_expr callee with
      | Some (head :: _ as path) when not (List.mem_assoc head locals) -> (
          match template_of_path st path with
          | Some t -> t.tret_type
          | None -> false)
      | _ -> false)
  | _ -> false

(* [@drop_value(T, value)] finishes an annotated must-consume value
   through its receiver-only finisher. That finisher is a generic
   instantiation when [T] is a container or another generic handle,
   and no call site names it, so checking the drop instantiates it
   here: container teardown of [List(List(i32))] instantiates
   [List(i32).deinit], whose own drop instantiates the next level.
   Concrete finishers need no instantiation; the annotation naming
   them keeps them reachable. Aggregates recurse to the annotated
   types inside them, matching the generated drop. *)
let instantiate_drop_finishers ops st depth span (ty : Ast.ty) =
  let last_name path =
    match List.rev path with id :: _ -> id.Ast.name | [] -> ""
  in
  let base_name name =
    match String.index_opt name '$' with
    | Some i -> String.sub name 0 i
    | None -> name
  in
  let receiver_only (t : template) =
    let value_params =
      List.filter
        (fun (p : Ast.param) ->
          match p.pty with Some ty -> not (is_type_ty ty) | None -> true)
        t.tsig.params
    in
    List.length value_params = 1
  in
  let instantiate_for owner targs =
    let decls =
      List.filter
        (fun (d : Hir.must_consume_decl) ->
          match d.mc_path with
          | [ _; decl_name ] -> decl_name = owner
          | _ -> false)
        st.must_consume_decls
    in
    let finishers =
      List.concat_map (fun (d : Hir.must_consume_decl) -> d.mc_finishers) decls
    in
    let finishers =
      if List.mem "deinit" finishers then
        "deinit" :: List.filter (fun f -> f <> "deinit") finishers
      else finishers
    in
    List.iter
      (fun finisher ->
        List.iter
          (fun (t : template) ->
            if
              t.tname = owner ^ "$" ^ finisher
              && receiver_only t
              && List.length t.ttype_params = List.length targs
            then ignore (ops.instantiate_fn st depth t targs span))
          st.templates)
      finishers
  in
  let rec walk seen (ty : Ast.ty) =
    match ty.tdesc with
    | Ast.Ty_applied (path, args) ->
        instantiate_for (base_name (last_name path)) args;
        List.iter (walk seen) args
    | Ast.Ty_name path -> (
        let last = last_name path in
        match List.assoc_opt last st.struct_insts with
        | Some (key, args) ->
            let owner =
              match template_of_key st key with
              | Some t -> base_name t.tname
              | None -> base_name last
            in
            instantiate_for owner args;
            List.iter (walk seen) args
        | None -> (
            instantiate_for (base_name last) [];
            if not (List.mem last seen) then
              let seen = last :: seen in
              match List.assoc_opt last st.aliases with
              | Some target -> walk seen target
              | None -> (
                  match List.assoc_opt last st.structs with
                  | Some fields ->
                      List.iter (fun (f : Ast.field) -> walk seen f.fty) fields
                  | None -> ())))
    | Ast.Ty_optional inner | Ast.Ty_array (_, inner) -> walk seen inner
    | Ast.Ty_tuple members | Ast.Ty_union members ->
        List.iter (walk seen) members
    | Ast.Ty_record fields ->
        List.iter (fun (f : Ast.field) -> walk seen f.fty) fields
    | Ast.Ty_slice _ | Ast.Ty_pointer _ | Ast.Ty_many_pointer _
    | Ast.Ty_sentinel_pointer _ | Ast.Ty_fn _ | Ast.Ty_error | Ast.Ty_literal _
    | Ast.Ty_null | Ast.Ty_invalid ->
        ()
  in
  walk [] ty

let rec transform_expr_expected ops st depth subst (locals : locals)
    (expected : Ast.ty option) (e : Ast.expr) : Ast.expr =
  let mk desc = { Ast.edesc = desc; espan = e.espan } in
  let go = ops.expr st depth subst locals in
  let goe expected = ops.expr_expected st depth subst locals expected in
  match e.edesc with
  | Ast.Expr_dot_shorthand id -> (
      match
        desugar_shorthand ops st depth subst locals expected id None e.espan
      with
      | Some explicit -> explicit
      | None -> e)
  | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_invalid
    ->
      e
  | Ast.Expr_name [ id ] -> (
      match List.assoc_opt id.name subst with
      | Some ty -> mk (Ast.Expr_type (ops.ty st depth subst ty))
      | None ->
          if List.mem_assoc id.name locals then e
          else
            let names = qualify_path st [ id.name ] in
            if names = [ id.name ] then e
            else mk (Ast.Expr_name (List.map (fun n -> ident n e.espan) names)))
  | Ast.Expr_name path ->
      let names = List.map (fun i -> i.Ast.name) path in
      let qualified =
        match names with
        | head :: _ when List.mem_assoc head locals -> names
        | _ -> qualify_path st names
      in
      if qualified = names then e
      else mk (Ast.Expr_name (List.map (fun n -> ident n e.espan) qualified))
  | Ast.Expr_unary (op, a) ->
      let inner_expected =
        match (op, expected) with
        | Ast.Addr, Some { Ast.tdesc = Ast.Ty_pointer inner; _ } -> Some inner
        | Ast.Deref, Some ty ->
            Some { Ast.tdesc = Ast.Ty_pointer ty; tspan = e.espan }
        | _ -> None
      in
      mk (Ast.Expr_unary (op, goe inner_expected a))
  | Ast.Expr_binary (op, a, b) -> (
      match op with
      | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge ->
          (* [T == List(i32)]: when either side is type-shaped, a
             type-function call on the other side denotes its type. *)
          let type_cmp =
            type_shaped_operand st subst locals a
            || type_shaped_operand st subst locals b
          in
          let operand other x =
            match
              if type_cmp then type_operand ops st depth subst locals x
              else None
            with
            | Some ty_expr -> ty_expr
            | None -> goe (ops.receiver_ty st subst locals other) x
          in
          mk (Ast.Expr_binary (op, operand b a, operand a b))
      | _ -> mk (Ast.Expr_binary (op, go a, go b)))
  | Ast.Expr_range (lo, hi, incl) ->
      mk (Ast.Expr_range (Option.map go lo, Option.map go hi, incl))
  | Ast.Expr_field (recv, field) -> (
      (* A dotted path rooted at a module alias or a defining-module
         member, such as [mem.AllocError.OutOfMemory] inside a
         template body, must be qualified as a whole so it resolves
         in the importer. Field access on a local value is untouched. *)
      match path_of_expr e with
      | Some (head :: _ as names)
        when (not (List.mem_assoc head locals))
             &&
             match st.env with
             | Some t -> t.tmodule <> st.current_module
             | None -> false ->
          let qualified = qualify_path st names in
          if qualified <> names then
            mk (Ast.Expr_name (List.map (fun n -> ident n e.espan) qualified))
          else mk (Ast.Expr_field (go recv, field))
      | _ -> mk (Ast.Expr_field (go recv, field)))
  | Ast.Expr_tuple_index (recv, idx) -> mk (Ast.Expr_tuple_index (go recv, idx))
  | Ast.Expr_index (recv, idx) -> mk (Ast.Expr_index (go recv, go idx))
  | Ast.Expr_slice (recv, lo, hi, incl) ->
      mk (Ast.Expr_slice (go recv, Option.map go lo, Option.map go hi, incl))
  | Ast.Expr_propagate a -> mk (Ast.Expr_propagate (go a))
  | Ast.Expr_unwrap_optional a ->
      let inner_expected =
        Option.map
          (fun ty -> { Ast.tdesc = Ast.Ty_optional ty; tspan = e.espan })
          expected
      in
      mk (Ast.Expr_unwrap_optional (goe inner_expected a))
  | Ast.Expr_list elems ->
      let elem_expected =
        match expected with
        | Some { Ast.tdesc = Ast.Ty_slice (_, inner); _ }
        | Some { Ast.tdesc = Ast.Ty_array (_, inner); _ } ->
            Some inner
        | Some { Ast.tdesc = Ast.Ty_tuple elems_ty; _ }
          when List.length elems_ty = List.length elems ->
            None
        | _ -> None
      in
      let tuple_expected =
        match expected with
        | Some { Ast.tdesc = Ast.Ty_tuple elems_ty; _ }
          when List.length elems_ty = List.length elems ->
            Some elems_ty
        | _ -> None
      in
      mk
        (Ast.Expr_list
           (match tuple_expected with
           | Some tys -> List.map2 (fun ty el -> goe (Some ty) el) tys elems
           | None -> List.map (goe elem_expected) elems))
  | Ast.Expr_vec (ty, elems) -> mk (Ast.Expr_vec (ty, List.map go elems))
  | Ast.Expr_record (path, fields) ->
      let path =
        match path with
        | Some [ id ] -> (
            match List.assoc_opt id.name st.aliases with
            | Some { Ast.tdesc = Ast.Ty_name [ target ]; _ } -> Some [ target ]
            | _ ->
                Some
                  (List.map
                     (fun n -> ident n e.espan)
                     (qualify_path st [ id.name ])))
        | Some p ->
            Some
              (List.map
                 (fun n -> ident n e.espan)
                 (qualify_path st (List.map (fun i -> i.Ast.name) p)))
        | None -> None
      in
      let field_ty name =
        let from_fields fs =
          Option.map
            (fun (f : Ast.field) -> f.Ast.fty)
            (List.find_opt (fun (f : Ast.field) -> f.Ast.fname.name = name) fs)
        in
        match expected with
        | Some { Ast.tdesc = Ast.Ty_record fs; _ } -> from_fields fs
        | _ -> (
            let type_name =
              match path with
              | Some ids -> (
                  match List.rev ids with
                  | last :: _ -> Some last.Ast.name
                  | [] -> None)
              | None -> (
                  match expected with
                  | Some { Ast.tdesc = Ast.Ty_name ids; _ }
                  | Some { Ast.tdesc = Ast.Ty_applied (ids, _); _ } -> (
                      match List.rev ids with
                      | last :: _ -> Some last.Ast.name
                      | [] -> None)
                  | _ -> None)
            in
            match type_name with
            | Some name -> (
                match List.assoc_opt name st.structs with
                | Some fs -> from_fields fs
                | None -> None)
            | None -> None)
      in
      mk
        (Ast.Expr_record
           ( path,
             List.map (fun (id, v) -> (id, goe (field_ty id.Ast.name) v)) fields
           ))
  | Ast.Expr_block b ->
      mk (Ast.Expr_block (ops.block_expected st depth subst locals expected b))
  | Ast.Expr_if ife ->
      mk
        (Ast.Expr_if
           {
             ife with
             Ast.if_cond = go ife.if_cond;
             if_then =
               ops.block_expected st depth subst locals expected ife.if_then;
             if_else =
               Option.map
                 (function
                   | Ast.Else_block b ->
                       Ast.Else_block
                         (ops.block_expected st depth subst locals expected b)
                   | Ast.Else_if e2 -> Ast.Else_if (goe expected e2))
                 ife.if_else;
           })
  | Ast.Expr_switch (scrut, arms) ->
      mk
        (Ast.Expr_switch
           ( (match type_operand ops st depth subst locals scrut with
             | Some ty_expr -> ty_expr
             | None -> go scrut),
             List.map
               (fun (arm : Ast.arm) ->
                 {
                   arm with
                   Ast.arm_pat =
                     Option.map (ops.pattern st depth subst) arm.arm_pat;
                   arm_guard = Option.map go arm.arm_guard;
                   arm_body =
                     ops.block_expected st depth subst locals expected
                       arm.arm_body;
                 })
               arms ))
  | Ast.Expr_while (label, cond, capture, body) ->
      mk
        (Ast.Expr_while
           (label, go cond, capture, ops.block st depth subst locals body))
  | Ast.Expr_closure (sig_, body) ->
      if type_params_of sig_ <> [] then
        error st e.espan
          "a closure cannot take a `T: type` parameter. Type functions must be \
           named declarations at module level, for example `fn max(T: type, a: \
           T, b: T): T`";
      let sig_ = ops.sig_ st depth subst sig_ in
      let saved_ret = st.ret_ty in
      st.ret_ty <- sig_.Ast.ret;
      let body = ops.block st depth subst locals body in
      st.ret_ty <- saved_ret;
      mk (Ast.Expr_closure (sig_, body))
  | Ast.Expr_intrinsic (id, args) when id.name = "name_of" -> (
      match transform_name_of ops st depth subst locals e args with
      | Some folded -> folded
      | None ->
          mk
            (Ast.Expr_intrinsic (id, List.map (fun (a : Ast.expr) -> go a) args))
      )
  | Ast.Expr_intrinsic (id, args) ->
      let transformed =
        List.map
          (fun (a : Ast.expr) ->
            match a.edesc with
            | Ast.Expr_type ty ->
                {
                  Ast.edesc = Ast.Expr_type (ops.ty st depth subst ty);
                  espan = a.espan;
                }
            | Ast.Expr_name [ tid ] when List.mem_assoc tid.name subst ->
                {
                  Ast.edesc =
                    Ast.Expr_type
                      (ops.ty st depth subst (List.assoc tid.name subst));
                  espan = a.espan;
                }
            | _ when id.name = "type_eq" -> (
                match type_operand ops st depth subst locals a with
                | Some ty_expr -> ty_expr
                | None -> go a)
            | _ -> go a)
          args
      in
      (if id.name = "drop_value" then
         match transformed with
         | { Ast.edesc = Ast.Expr_type ty; _ } :: _ ->
             instantiate_drop_finishers ops st depth e.espan ty
         | _ -> ());
      mk (Ast.Expr_intrinsic (id, transformed))
  | Ast.Expr_type ty -> mk (Ast.Expr_type (ops.ty st depth subst ty))
  | Ast.Expr_unsafe b ->
      mk (Ast.Expr_unsafe (ops.block_expected st depth subst locals expected b))
  | Ast.Expr_comptime b ->
      mk
        (Ast.Expr_comptime (ops.block_expected st depth subst locals expected b))
  | Ast.Expr_asm (template, operands) ->
      mk
        (Ast.Expr_asm
           (template, List.map (fun (v, name) -> (go v, name)) operands))
  | Ast.Expr_call (callee, args) -> (
      match callee.edesc with
      | Ast.Expr_dot_shorthand id -> (
          match
            desugar_shorthand ops st depth subst locals expected id (Some args)
              e.espan
          with
          | Some explicit -> explicit
          | None -> transform_call ops st depth subst locals e callee args)
      | _ ->
          transform_call_expected ops st depth subst locals expected e callee
            args)

and transform_call_expected ops st depth subst locals expected (e : Ast.expr)
    callee args : Ast.expr =
  let mk desc = { Ast.edesc = desc; espan = e.espan } in
  let go = ops.expr st depth subst locals in
  let param_tys =
    let sig_params (sig_ : Ast.fn_sig) =
      List.filter_map
        (fun (p : Ast.param) ->
          match (p.pdesc, p.pty) with
          | Ast.Param_name id, Some ty
            when id.name <> "self" && not (is_type_ty ty) ->
              Some (Some id.name, ty)
          | Ast.Param_pattern _, Some ty -> Some (None, ty)
          | _ -> None)
        sig_.params
    in
    match callee.edesc with
    | Ast.Expr_name path -> (
        let names = List.map (fun i -> i.Ast.name) path in
        match template_of_path st names with
        | Some t -> sig_params t.tsig
        | None -> (
            match names with
            | [ name ] -> (
                match List.find_opt (fun (n, _, _) -> n = name) st.fn_decls with
                | Some (_, sig_, _) -> sig_params sig_
                | None -> [])
            | _ -> []))
    | Ast.Expr_field (recv, method_id) -> (
        let owner =
          match recv.edesc with
          | Ast.Expr_call (type_callee, _) -> (
              match path_of_expr type_callee with
              | Some path -> (
                  match List.rev path with x :: _ -> Some x | [] -> None)
              | None -> None)
          | _ -> (
              match path_of_expr recv with
              | Some path -> (
                  match List.rev path with x :: _ -> Some x | [] -> None)
              | None -> None)
        in
        match owner with
        | Some owner -> (
            let symbol = owner ^ "$" ^ method_id.name in
            match List.find_opt (fun t -> t.tname = symbol) st.templates with
            | Some t -> sig_params t.tsig
            | None -> (
                match
                  List.find_opt (fun (n, _, _) -> n = symbol) st.fn_decls
                with
                | Some (_, sig_, _) -> sig_params sig_
                | None -> []))
        | None -> [])
    | _ -> []
  in
  let go_args args =
    List.mapi
      (fun i (a : Ast.arg) ->
        let arg_expected =
          match a.arg_name with
          | Some nid ->
              Option.map snd
                (List.find_opt (fun (n, _) -> n = Some nid.name) param_tys)
          | None -> Option.map snd (List.nth_opt param_tys i)
        in
        {
          a with
          Ast.arg_expr =
            ops.expr_expected st depth subst locals arg_expected a.arg_expr;
        })
      args
  in
  let callee =
    match callee.edesc with
    | Ast.Expr_field (recv, method_id) -> (
        match recv.edesc with
        | Ast.Expr_call ({ Ast.edesc = Ast.Expr_dot_shorthand _; _ }, _)
        | Ast.Expr_dot_shorthand _ ->
            {
              callee with
              Ast.edesc =
                Ast.Expr_field
                  ( ops.expr_expected st depth subst locals expected recv,
                    method_id );
            }
        | _ -> callee)
    | _ -> callee
  in
  let call_template t =
    if t.tret_type then (
      error st e.espan
        ("`" ^ t.tdisplay
       ^ "` returns a type, so it cannot be called for a value. Bind it first, \
          for example `const IntList = " ^ t.tdisplay
       ^ "(i32)`, then use `IntList` as a type");
      mk (Ast.Expr_call (go callee, go_args args)))
    else
      match ops.type_args st depth subst t args e.espan with
      | Some targs ->
          let name = ops.instantiate_fn st depth t targs e.espan in
          mk
            (Ast.Expr_call
               ( {
                   Ast.edesc = Ast.Expr_name [ ident name callee.espan ];
                   espan = callee.espan;
                 },
                 go_args (ops.value_args t args) ))
      | None -> mk Ast.Expr_unreachable
  in
  (* Associated constructors: [sync.Mutex(i64).init(alloc, 0)],
     [sync.Once.init(alloc)], [sync.Frozen(T).freeze(alloc, v)],
     [collections.List(i32).init(alloc)],
     [collections.FixedString.on_buf(buf)], [time.Duration.from_seconds(2)].
     The defining functions are prefixed by type ([mutex_init],
     [once_init], [frozen_freeze], [list_init], [fixed_string_on_buf],
     [duration_from_seconds]) in the type's module and are
     unmarked, so the prefixed spelling is not a public
     free function. *)
  let assoc_call =
    match callee.edesc with
    | Ast.Expr_field (recv, method_id)
      when match recv.edesc with
           | Ast.Expr_call _ -> true
           | _ -> (
               match path_of_expr recv with
               | Some path when List.length path >= 2 ->
                   let owner =
                     match List.rev path with x :: _ -> x | [] -> ""
                   in
                   String.length owner > 0
                   && owner.[0] >= 'A'
                   && owner.[0] <= 'Z'
               | Some [ name ] ->
                   List.mem_assoc name st.structs
                   || List.mem_assoc name st.aliases
               | _ -> false) -> (
        let ctor_name type_name = Some (type_name ^ "$" ^ method_id.name) in
        match recv.edesc with
        | Ast.Expr_call (type_callee, type_call_args) -> (
            match path_of_expr type_callee with
            | Some path -> (
                let type_name =
                  match List.rev path with x :: _ -> x | [] -> ""
                in
                let written =
                  List.filter_map
                    (fun (a : Ast.arg) ->
                      ops.type_arg st depth subst a.arg_expr)
                    type_call_args
                in
                let actual_owner : Ast.ty =
                  {
                    Ast.tdesc =
                      Ast.Ty_applied
                        (List.map (fun n -> ident n callee.espan) path, written);
                    tspan = callee.espan;
                  }
                in
                let spec_symbol =
                  Ast.fn_symbol_name (Some actual_owner) []
                    { Ast.name = method_id.name; nspan = method_id.nspan }
                in
                let no_self (sig_ : Ast.fn_sig) =
                  not
                    (List.exists
                       (fun (param : Ast.param) ->
                         match param.pdesc with
                         | Ast.Param_name id -> id.name = "self"
                         | _ -> false)
                       sig_.params)
                in
                let rewrite path =
                  Some
                    (mk
                       (Ast.Expr_call
                          ( {
                              Ast.edesc =
                                Ast.Expr_name
                                  (List.map
                                     (fun n -> ident n callee.espan)
                                     path);
                              espan = callee.espan;
                            },
                            go_args args )))
                in
                let local_spec =
                  List.find_opt
                    (fun (name, sig_, _) -> name = spec_symbol && no_self sig_)
                    st.fn_decls
                in
                let imported_spec =
                  List.find_opt
                    (fun (_, name, sig_) -> name = spec_symbol && no_self sig_)
                    st.imported_specs
                in
                match (local_spec, imported_spec) with
                | Some (name, _, _), _ -> rewrite [ name ]
                | None, Some (canonical, name, _) ->
                    rewrite [ "\x00" ^ canonical; name ]
                | None, None -> (
                    let owner_base (t : template) =
                      match t.towner with
                      | Some owner -> (
                          match owner.tdesc with
                          | Ast.Ty_applied (path, _) -> (
                              match List.rev path with
                              | last :: _ -> Some last.Ast.name
                              | [] -> None)
                          | Ast.Ty_name path -> (
                              match List.rev path with
                              | last :: _ -> Some last.Ast.name
                              | [] -> None)
                          | _ -> None)
                      | None -> None
                    in
                    let candidates =
                      List.filter
                        (fun t ->
                          String.ends_with ~suffix:("$" ^ method_id.name)
                            t.tname
                          && owner_base t = Some type_name
                          && (t.tvis = Ast.Pub
                             || t.tmodule = st.current_module
                             ||
                             match st.env with
                             | Some env_t -> env_t.tmodule = t.tmodule
                             | None -> false)
                          && no_self t.tsig)
                        st.templates
                    in
                    let matched =
                      List.filter_map
                        (fun t ->
                          match t.towner with
                          | Some owner -> (
                              match
                                Typeck_method_pattern.match_pattern
                                  ~binders:t.tbinders ~rigid:[] owner
                                  actual_owner
                              with
                              | Some bindings ->
                                  Some
                                    ( Typeck_method_pattern.specificity_score
                                        t.tbinders owner,
                                      t,
                                      bindings )
                              | None -> None)
                          | None -> None)
                        candidates
                    in
                    match
                      List.sort (fun (a, _, _) (b, _, _) -> compare b a) matched
                    with
                    | (_, t, bindings) :: _ ->
                        let bindings = ref bindings in
                        let remaining () =
                          List.filter
                            (fun (n, _) -> not (List.mem_assoc n !bindings))
                            t.ttype_params
                        in
                        if remaining () <> [] then (
                          let value_params =
                            List.filter
                              (fun (p : Ast.param) ->
                                match p.pdesc with
                                | Ast.Param_name id ->
                                    not (List.mem_assoc id.name t.ttype_params)
                                | _ -> false)
                              t.tsig.params
                          in
                          List.iter2
                            (fun (p : Ast.param) (a : Ast.arg) ->
                              match p.pty with
                              | Some pat -> (
                                  let actual =
                                    match a.arg_expr.edesc with
                                    | Ast.Expr_closure (sig_, _) ->
                                        Some
                                          {
                                            Ast.tdesc = Ast.Ty_fn sig_;
                                            tspan = a.arg_expr.espan;
                                          }
                                    | Ast.Expr_name [ id ] ->
                                        List.assoc_opt id.name locals
                                    | Ast.Expr_literal lit -> (
                                        match lit.Ast.lkind with
                                        | Ast.Lit_int ->
                                            Some
                                              (ty_name "i32" a.arg_expr.espan)
                                        | Ast.Lit_float ->
                                            Some
                                              (ty_name "f64" a.arg_expr.espan)
                                        | Ast.Lit_string | Ast.Lit_raw_string
                                        | Ast.Lit_fenced_string ->
                                            Some
                                              (ty_name "str" a.arg_expr.espan)
                                        | Ast.Lit_char ->
                                            Some
                                              (ty_name "char" a.arg_expr.espan)
                                        | Ast.Lit_bool ->
                                            Some
                                              (ty_name "bool" a.arg_expr.espan))
                                    | _ ->
                                        receiver_ty ops st subst locals
                                          a.arg_expr
                                  in
                                  match actual with
                                  | Some actual -> (
                                      match
                                        Typeck_method_pattern.match_pattern
                                          ~binders:(List.map fst (remaining ()))
                                          ~rigid:[] pat actual
                                      with
                                      | Some found ->
                                          bindings := found @ !bindings
                                      | None -> ())
                                  | None -> ())
                              | None -> ())
                            (List.filteri
                               (fun i _ -> i < List.length args)
                               value_params)
                            (List.filteri
                               (fun i _ -> i < List.length value_params)
                               args);
                          match (expected, t.tsig.ret) with
                          | Some expected_ty, Some ret_ty -> (
                              match
                                Typeck_method_pattern.match_pattern
                                  ~binders:(List.map fst (remaining ()))
                                  ~rigid:[] ret_ty expected_ty
                              with
                              | Some found -> bindings := found @ !bindings
                              | None -> ())
                          | _ -> ());
                        if remaining () <> [] then (
                          error st e.espan
                            ("cannot infer `"
                            ^ fst (List.hd (remaining ()))
                            ^ "` for `" ^ method_id.name
                            ^ "`; it is inferred from the arguments, or \
                               annotate the binding");
                          Some (mk Ast.Expr_unreachable))
                        else
                          let targs =
                            List.map
                              (fun (n, _) -> List.assoc n !bindings)
                              t.ttype_params
                          in
                          let name =
                            ops.instantiate_fn st depth t targs e.espan
                          in
                          rewrite [ name ]
                    | [] -> (
                        let receiver_templates =
                          List.filter
                            (fun t ->
                              String.ends_with ~suffix:("$" ^ method_id.name)
                                t.tname
                              && owner_base t = Some type_name
                              && not (no_self t.tsig))
                            st.templates
                        in
                        if receiver_templates <> [] then (
                          error st e.espan
                            ("`" ^ method_id.name
                           ^ "` is a receiver method on `"
                            ^ Ast.ty_display [] actual_owner
                            ^ "`; call it on a value, for example `value."
                            ^ method_id.name ^ "(...)`, not on the type");
                          Some (mk Ast.Expr_unreachable))
                        else
                          let spec_displays =
                            List.filter_map
                              (fun (name, sig_, _) ->
                                match String.split_on_char '$' name with
                                | owner :: _ :: _ as parts
                                  when owner = type_name
                                       && (match List.rev parts with
                                         | last :: _ -> last = method_id.name
                                         | [] -> false)
                                       && no_self sig_ -> (
                                    match sig_.ret with
                                    | Some ret -> Some (Ast.ty_display [] ret)
                                    | None -> None)
                                | _ -> None)
                              st.fn_decls
                            @ List.filter_map
                                (fun (_, name, sig_) ->
                                  match String.split_on_char '$' name with
                                  | owner :: _ :: _ as parts
                                    when owner = type_name
                                         && (match List.rev parts with
                                           | last :: _ -> last = method_id.name
                                           | [] -> false)
                                         && no_self sig_ -> (
                                      match sig_.ret with
                                      | Some ret -> Some (Ast.ty_display [] ret)
                                      | None -> None)
                                  | _ -> None)
                                st.imported_specs
                            @ List.filter_map
                                (fun t ->
                                  match t.towner with
                                  | Some owner
                                    when t.tbinders
                                         <> Ast.binder_names
                                              (match owner.tdesc with
                                              | Ast.Ty_applied (_, args) ->
                                                  List.filter_map
                                                    (fun (a : Ast.ty) ->
                                                      match a.tdesc with
                                                      | Ast.Ty_name [ id ] ->
                                                          Some id
                                                      | _ -> None)
                                                    args
                                              | _ -> []) ->
                                      Some
                                        (Ast.ty_display
                                           (List.map
                                              (fun n ->
                                                {
                                                  Ast.name = n;
                                                  nspan = callee.espan;
                                                })
                                              t.tbinders)
                                           owner)
                                  | _ -> None)
                                candidates
                          in
                          match spec_displays with
                          | display :: _ ->
                              error st e.espan
                                ("`" ^ method_id.name ^ "` exists only on `"
                               ^ display ^ "`, not on `"
                                ^ Ast.ty_display [] actual_owner
                                ^ "`");
                              Some (mk Ast.Expr_unreachable)
                          | [] -> None)))
            | None -> None)
        | _ -> (
            match path_of_expr recv with
            | Some path
              when not
                     (match path with
                     | head :: _ -> List.mem_assoc head locals
                     | [] -> false) -> (
                let type_name =
                  match List.rev path with x :: _ -> x | [] -> ""
                in
                match ctor_name type_name with
                | Some ctor
                  when let no_self (sig_ : Ast.fn_sig) =
                         match sig_.params with
                         | first :: _ -> (
                             match first.pdesc with
                             | Ast.Param_name id -> id.name <> "self"
                             | _ -> true)
                         | [] -> true
                       in
                       List.exists
                         (fun (name, sig_, _) -> name = ctor && no_self sig_)
                         st.fn_decls
                       || List.exists
                            (fun (_, name, sig_) -> name = ctor && no_self sig_)
                            st.imported_specs
                       || List.exists
                            (fun t -> t.tname = ctor && no_self t.tsig)
                            st.templates ->
                    let ctor_path =
                      match List.rev path with
                      | _ :: rest -> List.rev rest @ [ ctor ]
                      | [] -> [ ctor ]
                    in
                    (* Mark the module segment internal: the
                       defining function is unmarked, reached
                       only through this associated form, never by
                       its prefixed spelling in source. *)
                    let ctor_path =
                      match ctor_path with
                      | head :: (_ :: _ as rest) -> ("\x00" ^ head) :: rest
                      | path -> path
                    in
                    Some
                      (mk
                         (Ast.Expr_call
                            ( {
                                Ast.edesc =
                                  Ast.Expr_name
                                    (List.map
                                       (fun n -> ident n callee.espan)
                                       ctor_path);
                                espan = callee.espan;
                              },
                              go_args args )))
                | Some _ | None -> None)
            | _ -> None))
    | _ -> None
  in
  match assoc_call with
  | Some rewritten -> rewritten
  | None -> (
      match callee.edesc with
      | Ast.Expr_name [ id ] when List.mem_assoc id.name subst ->
          let ty = List.assoc id.name subst in
          mk
            (Ast.Expr_call
               ( {
                   Ast.edesc = Ast.Expr_type (ops.ty st depth subst ty);
                   espan = callee.espan;
                 },
                 go_args args ))
      | _ -> (
          (* Qualified template call: m.max(i32, ...), re.helper.max(...),
         or a bare template from this module or the defining module of
         the template being instantiated. *)
          let path_template =
            match path_of_expr callee with
            | Some path
              when not
                     (match path with
                     | head :: _ -> List.mem_assoc head locals
                     | [] -> false) ->
                template_of_path st path
            | _ -> None
          in
          match path_template with
          | Some t -> call_template t
          | None -> (
              match callee.edesc with
              | Ast.Expr_field (recv, method_id) -> (
                  let recv_is_module =
                    match path_of_expr recv with
                    | Some path -> (
                        List.mem_assoc path st.alias_paths
                        ||
                        match st.env with
                        | Some t ->
                            List.mem_assoc
                              (match path with [ a ] -> a | _ -> "")
                              t.tenv_imports
                        | None -> false)
                    | None -> false
                  in
                  let candidates =
                    if recv_is_module then []
                    else
                      List.filter
                        (fun t ->
                          (t.tname = method_id.name
                          ||
                          (* Method-only generic definitions are
                         prefixed by owner ([mutex_with],
                         [list_deinit], [map_get]) because several
                         owners share method names; the self-type
                         match in [infer_method] selects the right
                         one. They are unmarked, so the
                         prefixed spelling is not a public free
                         function. *)
                          String.ends_with ~suffix:("$" ^ method_id.name)
                            t.tname)
                          && (not t.tret_type)
                          && (t.tvis = Ast.Pub
                             || t.tmodule = st.current_module
                             ||
                             match st.env with
                             | Some env_t -> env_t.tmodule = t.tmodule
                             | None -> false))
                        st.templates
                  in
                  (* A non-generic specialization beats every
                     generic definition: [Box(u8).get] over
                     [Box(T: type).get] for a [Box(u8)] receiver. *)
                  let spec_call =
                    if recv_is_module then None
                    else
                      match receiver_ty ops st subst locals recv with
                      | None -> None
                      | Some recv_ty -> (
                          let recv_ty = subst_ty subst recv_ty in
                          let recv_ty =
                            match recv_ty.tdesc with
                            | Ast.Ty_name [ id ] -> (
                                match
                                  List.assoc_opt id.name st.struct_insts
                                with
                                | Some (_tkey, targs) ->
                                    let base =
                                      match
                                        String.split_on_char '$' id.name
                                      with
                                      | base :: _ -> base
                                      | [] -> id.name
                                    in
                                    {
                                      Ast.tdesc =
                                        Ast.Ty_applied
                                          ([ ident base recv_ty.tspan ], targs);
                                      tspan = recv_ty.tspan;
                                    }
                                | None -> recv_ty)
                            | _ -> recv_ty
                          in
                          let spec_symbol =
                            Ast.fn_symbol_name
                              (Some
                                 (match recv_ty.tdesc with
                                 | Ast.Ty_pointer inner -> inner
                                 | _ -> recv_ty))
                              []
                              {
                                Ast.name = method_id.name;
                                nspan = method_id.nspan;
                              }
                          in
                          let has_self (sig_ : Ast.fn_sig) =
                            match sig_.params with
                            | first :: _ -> (
                                match first.pdesc with
                                | Ast.Param_name id -> id.name = "self"
                                | _ -> false)
                            | [] -> false
                          in
                          let matches name sig_ =
                            name = spec_symbol && has_self sig_
                            && List.length (String.split_on_char '$' name) >= 3
                          in
                          let local =
                            List.find_opt
                              (fun (name, sig_, _) -> matches name sig_)
                              st.fn_decls
                          in
                          let imported =
                            match local with
                            | Some _ -> None
                            | None ->
                                List.find_opt
                                  (fun (_, name, sig_) -> matches name sig_)
                                  st.imported_specs
                          in
                          let rewrite path sig_ =
                            let self_is_pointer =
                              match sig_.Ast.params with
                              | first :: _ -> (
                                  match first.pty with
                                  | Some { Ast.tdesc = Ast.Ty_pointer _; _ } ->
                                      true
                                  | _ -> false)
                              | [] -> false
                            in
                            let base = go recv in
                            let recv_expr =
                              if
                                self_is_pointer
                                &&
                                match recv_ty.Ast.tdesc with
                                | Ast.Ty_pointer _ -> false
                                | _ -> true
                              then
                                {
                                  Ast.edesc = Ast.Expr_unary (Ast.Addr, base);
                                  espan = recv.espan;
                                }
                              else if
                                (not self_is_pointer)
                                &&
                                match recv_ty.Ast.tdesc with
                                | Ast.Ty_pointer _ -> true
                                | _ -> false
                              then
                                {
                                  Ast.edesc = Ast.Expr_unary (Ast.Deref, base);
                                  espan = recv.espan;
                                }
                              else base
                            in
                            let recv_arg : Ast.arg =
                              {
                                Ast.arg_name = None;
                                arg_spread = false;
                                arg_expr = recv_expr;
                                arg_span = recv.espan;
                              }
                            in
                            mk
                              (Ast.Expr_call
                                 ( {
                                     Ast.edesc =
                                       Ast.Expr_name
                                         (List.map
                                            (fun n -> ident n callee.espan)
                                            path);
                                     espan = callee.espan;
                                   },
                                   recv_arg :: go_args args ))
                          in
                          match (local, imported) with
                          | Some (name, sig_, _), _ ->
                              Some (rewrite [ name ] sig_)
                          | None, Some (canonical, name, sig_) ->
                              Some (rewrite [ "\x00" ^ canonical; name ] sig_)
                          | None, None -> None)
                  in
                  match spec_call with
                  | Some rewritten -> rewritten
                  | None -> (
                      let matched = ref [] in
                      let failed = ref false in
                      List.iter
                        (fun t ->
                          let diags_before = st.diags in
                          match
                            infer_method ops st depth subst locals expected t
                              recv args e.espan
                          with
                          | `Matched (targs, extra_args, score) ->
                              st.diags <- diags_before;
                              matched :=
                                (score, t, targs, extra_args) :: !matched
                          | `No_match -> st.diags <- diags_before
                          | `Failed ->
                              if !matched = [] && not !failed then
                                failed := true
                              else st.diags <- diags_before)
                        candidates;
                      match
                        List.sort
                          (fun (a, _, _, _) (b, _, _, _) -> compare b a)
                          !matched
                      with
                      | (_, t, targs, extra_args) :: _ ->
                          let name =
                            ops.instantiate_fn st depth t targs e.espan
                          in
                          let self_is_pointer =
                            List.exists
                              (fun (p : Ast.param) ->
                                match (p.pdesc, p.pty) with
                                | ( Ast.Param_name id,
                                    Some { Ast.tdesc = Ast.Ty_pointer _; _ } )
                                  when id.name = "self" ->
                                    true
                                | _ -> false)
                              t.tsig.params
                          in
                          let recv_is_pointer =
                            match receiver_ty ops st subst locals recv with
                            | Some { Ast.tdesc = Ast.Ty_pointer _; _ } -> true
                            | _ -> false
                          in
                          let recv_expr =
                            let base = go recv in
                            if self_is_pointer && not recv_is_pointer then
                              {
                                Ast.edesc = Ast.Expr_unary (Ast.Addr, base);
                                espan = recv.espan;
                              }
                            else if (not self_is_pointer) && recv_is_pointer
                            then
                              (* Value self on a [*T] receiver: borrow
                                 through the pointer. The dereference
                                 is the compiler's receiver adjustment,
                                 not a user raw dereference, so the
                                 call checker exempts this span from
                                 the unsafe requirement. *)
                              {
                                Ast.edesc = Ast.Expr_unary (Ast.Deref, base);
                                espan = recv.espan;
                              }
                            else base
                          in
                          let recv_arg : Ast.arg =
                            {
                              Ast.arg_name = None;
                              arg_spread = false;
                              arg_expr = recv_expr;
                              arg_span = recv.espan;
                            }
                          in
                          mk
                            (Ast.Expr_call
                               ( {
                                   Ast.edesc =
                                     Ast.Expr_name [ ident name callee.espan ];
                                   espan = callee.espan;
                                 },
                                 recv_arg :: go_args extra_args ))
                      | [] ->
                          if !failed then mk Ast.Expr_unreachable
                          else mk (Ast.Expr_call (go callee, go_args args))))
              | Ast.Expr_type ty ->
                  mk
                    (Ast.Expr_call
                       ( {
                           Ast.edesc = Ast.Expr_type (ops.ty st depth subst ty);
                           espan = callee.espan;
                         },
                         go_args args ))
              | _ -> mk (Ast.Expr_call (go callee, go_args args)))))

and transform_expr ops st depth subst locals e =
  transform_expr_expected ops st depth subst locals None e

and transform_call ops st depth subst locals e callee args =
  transform_call_expected ops st depth subst locals None e callee args

(* Receiver type inference runs inside a template instantiation, so
   it takes the instantiation's [subst]: resolving a nested call's
   type arguments without it instantiates types over the outer
   template's unsubstituted parameters. *)
and receiver_ty ops st subst locals (recv : Ast.expr) : Ast.ty option =
  match recv.edesc with
  | Ast.Expr_propagate inner -> (
      match receiver_ty ops st subst locals inner with
      | Some ty -> (
          match ty.Ast.tdesc with
          | Ast.Ty_union members ->
              List.find_opt
                (fun (m : Ast.ty) ->
                  match m.Ast.tdesc with
                  | Ast.Ty_name path ->
                      let last =
                        match List.rev path with
                        | id :: _ -> id.Ast.name
                        | [] -> ""
                      in
                      not (String.ends_with ~suffix:"Error" last)
                  | _ -> true)
                members
          | _ -> Some ty)
      | None -> None)
  | Ast.Expr_unwrap_optional inner -> (
      match receiver_ty ops st subst locals inner with
      | Some ty -> (
          match ty.Ast.tdesc with
          | Ast.Ty_optional elem -> Some elem
          | _ -> Some ty)
      | None -> None)
  | Ast.Expr_name [ id ] -> (
      match List.assoc_opt id.name locals with
      | Some _ as ty -> ty
      | None -> (
          match List.assoc_opt id.name st.aliases with
          | Some _ as ty -> ty
          | None -> None))
  | Ast.Expr_list elems ->
      (* Tuple literal: element types from each element, so
         [pair.0.push(x)] infers through the tuple. An element with
         no known type keeps its slot as invalid. *)
      Some
        {
          Ast.tdesc =
            Ast.Ty_tuple
              (List.map
                 (fun elem ->
                   match receiver_ty ops st subst locals elem with
                   | Some ty -> ty
                   | None -> { Ast.tdesc = Ast.Ty_invalid; tspan = elem.espan })
                 elems);
          tspan = recv.espan;
        }
  | Ast.Expr_tuple_index (inner, index) -> (
      match receiver_ty ops st subst locals inner with
      | Some ty -> (
          match ty.Ast.tdesc with
          | Ast.Ty_tuple elems -> List.nth_opt elems (int_of_string index)
          | _ -> None)
      | None -> None)
  | Ast.Expr_record (Some path, _) ->
      Some
        {
          Ast.tdesc =
            Ast.Ty_name
              (List.map
                 (fun n -> ident n recv.espan)
                 (qualify_path st (List.map (fun i -> i.Ast.name) path)));
          tspan = recv.espan;
        }
  | Ast.Expr_call (callee, args) -> (
      (* Associated constructor [Owner(T).init(...)]: locals inferred
         from it carry the type arguments for later method calls. The
         result is usually the owner type, but not always:
         [Channel(T).init_page] returns a [Sender(T), Receiver(T)]
         tuple, so ask the defining template or function for its
         declared return type and only fall back to the owner type
         when that lookup fails. *)
      match callee.edesc with
      | Ast.Expr_field (base, method_id) -> (
          let assoc_ret path type_call_args =
            let owner = match List.rev path with x :: _ -> x | [] -> "" in
            let ctor = owner ^ "$" ^ method_id.name in
            let ctor_path =
              match List.rev path with
              | _ :: rest -> List.rev rest @ [ ctor ]
              | [] -> [ ctor ]
            in
            let template =
              match template_of_path st ctor_path with
              | Some _ as t -> t
              | None -> (
                  match ctor_path with
                  | head :: [ ctor ] -> (
                      let canonical =
                        match template_of_path st path with
                        | Some owner_t -> owner_t.tmodule
                        | None -> List.assoc_opt [ head ] st.alias_paths
                      in
                      match canonical with
                      | Some canonical -> (
                          match
                            template_of_key st (canonical ^ "\x00" ^ ctor)
                          with
                          | Some t
                            when t.tvis = Ast.Pub
                                 || t.tmodule = st.current_module ->
                              Some t
                          | _ -> None)
                      | None -> None)
                  | _ -> None)
            in
            let from_template =
              match template with
              | Some t ->
                  let targs =
                    List.filter_map
                      (fun (a : Ast.arg) -> ops.type_arg st 0 subst a.arg_expr)
                      type_call_args
                  in
                  let targs =
                    let extra =
                      List.length targs - List.length t.ttype_params
                    in
                    if extra > 0 then List.filteri (fun i _ -> i >= extra) targs
                    else targs
                  in
                  if List.length targs = List.length t.ttype_params then (
                    let subst =
                      List.map2
                        (fun (pname, _) arg -> (pname, arg))
                        t.ttype_params targs
                    in
                    let saved = st.env in
                    st.env <- Some t;
                    let result = Option.map (ops.ty st 0 subst) t.tsig.ret in
                    st.env <- saved;
                    result)
                  else None
              | None -> (
                  match
                    List.find_opt (fun (n, _, _) -> n = ctor) st.fn_decls
                  with
                  | Some (_, sig_, _) ->
                      Option.map (subst_written_ty subst) sig_.Ast.ret
                  | None -> None)
            in
            match from_template with
            | Some _ as ty -> ty
            | None ->
                (* Imported associated constructor whose owner is an
                   alias ([collections.Bytes.init]): no type
                   arguments are written, so the declared return
                   type names the instantiation. *)
                Typeck_generic_imported.lookup_fn_ret st
                  (path @ [ method_id.name ])
          in
          match base.edesc with
          | (Ast.Expr_name _ | Ast.Expr_field _)
            when match path_of_expr base with
                 | Some path -> (
                     match List.rev path with
                     | last :: _ ->
                         String.length last > 0
                         && last.[0] >= 'A'
                         && last.[0] <= 'Z'
                     | [] -> false)
                 | None -> false -> (
              (* Associated constructor, possibly through a module
                 alias chain ([collections.Bytes.init]). *)
              match path_of_expr base with
              | Some names -> (
                  match assoc_ret names [] with
                  | Some _ as ty -> ty
                  | None ->
                      Some
                        {
                          Ast.tdesc =
                            Ast.Ty_name
                              (List.map (fun n -> ident n recv.espan) names);
                          tspan = recv.espan;
                        })
              | None -> None)
          | Ast.Expr_call (type_callee, type_args) -> (
              match path_of_expr type_callee with
              | Some path -> (
                  match assoc_ret path type_args with
                  | Some _ as ty -> ty
                  | None ->
                      (* Every written type argument counts, including
                         qualified and applied ones ([collections.String],
                         [collections.List(i32)]): dropping one truncates
                         the receiver type and every generic method on
                         the binding then fails to resolve. *)
                      let targs =
                        List.filter_map
                          (fun (a : Ast.arg) ->
                            ops.type_arg st 0 subst a.arg_expr)
                          type_args
                      in
                      if targs = [] then None
                      else
                        Some
                          {
                            Ast.tdesc =
                              Ast.Ty_applied
                                ( List.map (fun n -> ident n recv.espan) path,
                                  List.map (subst_written_ty subst) targs );
                            tspan = recv.espan;
                          })
              | None -> None)
          | Ast.Expr_name _ | Ast.Expr_field _ -> (
              (* A method call on a binding ([m.share()],
                 [m.replace(...)]) returns the method template's
                 declared return type at the receiver's type
                 arguments, so methods on the result resolve. An
                 imported plain function ([fs.read_file(...)])
                 likewise returns its declared return type. *)
              let from_method =
                match receiver_ty ops st subst locals base with
                | Some base_ty -> (
                    let owner_args =
                      match base_ty.Ast.tdesc with
                      | Ast.Ty_applied (path, args) ->
                          Some
                            ( (match List.rev path with
                              | id :: _ -> id.Ast.name
                              | [] -> ""),
                              args )
                      | Ast.Ty_name path -> (
                          match List.rev path with
                          | id :: _ -> (
                              match String.split_on_char '$' id.Ast.name with
                              | owner :: _ :: _ -> (
                                  match
                                    List.assoc_opt id.Ast.name st.struct_insts
                                  with
                                  | Some (_, args) -> Some (owner, args)
                                  | None -> Some (owner, []))
                              | _ -> Some (id.Ast.name, []))
                          | [] -> Some ("", []))
                      | _ -> None
                    in
                    match owner_args with
                    | Some (owner, args) -> (
                        match
                          List.find_opt
                            (fun t ->
                              t.tname = owner ^ "$" ^ method_id.name
                              && List.length t.ttype_params = List.length args)
                            st.templates
                        with
                        | Some t ->
                            let subst =
                              List.map2
                                (fun (pname, _) arg -> (pname, arg))
                                t.ttype_params args
                            in
                            Option.map (subst_written_ty subst) t.tsig.ret
                        | None -> None)
                    | None -> None)
                | None -> None
              in
              match from_method with
              | Some _ as ty -> ty
              | None -> (
                  match path_of_expr base with
                  | Some path ->
                      Typeck_generic_imported.lookup_fn_ret st
                        (path @ [ method_id.name ])
                  | None -> None))
          | _ -> None)
      | _ -> (
          match path_of_expr callee with
          | Some [ name ] when String.contains name '$' -> (
              match String.split_on_char '$' name with
              | owner :: method_name :: _hash :: encoded -> (
                  match
                    List.find_opt
                      (fun t -> t.tname = owner ^ "$" ^ method_name)
                      st.templates
                  with
                  | Some t when List.length encoded = List.length t.ttype_params
                    ->
                      let targs =
                        List.map
                          (fun seg ->
                            {
                              Ast.tdesc = Ast.Ty_name [ ident seg recv.espan ];
                              tspan = recv.espan;
                            })
                          encoded
                      in
                      let subst =
                        List.map2
                          (fun (pname, _) arg -> (pname, arg))
                          t.ttype_params targs
                      in
                      let saved = st.env in
                      st.env <- Some t;
                      let result = Option.map (ops.ty st 0 subst) t.tsig.ret in
                      st.env <- saved;
                      result
                  | _ -> None)
              | _ -> None)
          | Some [ name ]
            when List.exists (fun (n, _, _) -> n = name) st.fn_decls -> (
              match List.find_opt (fun (n, _, _) -> n = name) st.fn_decls with
              | Some (_, sig_, _) -> sig_.Ast.ret
              | None -> None)
          | Some path -> (
              match template_of_path st path with
              | Some t when not t.tret_type -> (
                  match ops.type_args st 0 subst t args recv.espan with
                  | Some targs ->
                      let subst =
                        List.map2
                          (fun (pname, _) arg -> (pname, arg))
                          t.ttype_params targs
                      in
                      let saved = st.env in
                      st.env <- Some t;
                      let result = Option.map (ops.ty st 0 subst) t.tsig.ret in
                      st.env <- saved;
                      result
                  | None -> Typeck_generic_imported.lookup_fn_ret st path)
              | _ -> Typeck_generic_imported.lookup_fn_ret st path)
          | None -> None))
  | Ast.Expr_field (recv2, field) -> (
      (* Field receiver such as [self.bytes.push(x)]: resolve the
         field type from the struct registry when the base type is
         known, so generic methods on fields infer their type
         arguments. *)
      match receiver_ty ops st subst locals recv2 with
      | None -> None
      | Some base_ty -> (
          let rec unwrap (ty : Ast.ty) =
            match ty.tdesc with
            | Ast.Ty_pointer inner -> unwrap inner
            | Ast.Ty_name [ id ] -> (
                match List.assoc_opt id.name st.aliases with
                | Some aliased -> unwrap aliased
                | None -> ty)
            | _ -> ty
          in
          let base_ty = unwrap base_ty in
          match base_ty.tdesc with
          | Ast.Ty_name path -> (
              let name =
                match List.rev path with last :: _ -> last.Ast.name | [] -> ""
              in
              match List.assoc_opt name st.structs with
              | Some fields -> (
                  match
                    Option.map
                      (fun (f : Ast.field) -> f.fty)
                      (List.find_opt
                         (fun (f : Ast.field) -> f.fname.name = field.name)
                         fields)
                  with
                  | Some _ as ty -> ty
                  | None ->
                      Typeck_generic_imported.lookup_field_ty st base_ty
                        field.name)
              | None ->
                  Typeck_generic_imported.lookup_field_ty st base_ty field.name)
          | Ast.Ty_applied _ ->
              Typeck_generic_imported.lookup_field_ty st base_ty field.name
          | _ -> None))
  | Ast.Expr_index (base, index) -> (
      match receiver_ty ops st subst locals base with
      | Some { Ast.tdesc = Ast.Ty_slice (_, elem); _ }
      | Some { Ast.tdesc = Ast.Ty_array (_, elem); _ } ->
          Some elem
      | Some { Ast.tdesc = Ast.Ty_tuple elems; _ } -> (
          (* Array literal local: element types tracked as a tuple. *)
          match index.edesc with
          | Ast.Expr_literal lit ->
              Option.bind (int_of_string_opt lit.ltext) (List.nth_opt elems)
          | _ -> (
              match elems with
              | elem :: rest
                when List.for_all
                       (fun other -> encode_ty other = encode_ty elem)
                       rest ->
                  Some elem
              | _ -> None))
      | _ -> None)
  | Ast.Expr_unary (Ast.Deref, inner) -> (
      match receiver_ty ops st subst locals inner with
      | Some { Ast.tdesc = Ast.Ty_pointer elem; _ }
      | Some { Ast.tdesc = Ast.Ty_many_pointer elem; _ } ->
          Some elem
      | _ -> None)
  | _ -> None

and infer_method ops st depth subst locals expected (t : template) recv args
    span : [ `Matched of Ast.ty list * Ast.arg list * int | `No_match | `Failed ]
    =
  match receiver_ty ops st subst locals recv with
  | None -> `No_match
  | Some recv_ty ->
      let recv_ty = subst_ty subst recv_ty in
      let self_param =
        List.find_opt
          (fun (p : Ast.param) ->
            match p.pdesc with
            | Ast.Param_name id -> id.name = "self"
            | _ -> false)
          t.tsig.params
      in
      let bindings = ref [] in
      let rec match_ty (pat : Ast.ty) (actual : Ast.ty) : bool =
        let pat_is_param =
          match pat.tdesc with
          | Ast.Ty_name [ id ] -> List.mem_assoc id.name t.ttype_params
          | _ -> false
        in
        let actual =
          if pat_is_param then actual
          else
            match actual.tdesc with
            | Ast.Ty_name [ id ] -> (
                match List.assoc_opt id.name st.aliases with
                | Some aliased -> aliased
                | None -> actual)
            | Ast.Ty_name path -> (
                (* A field declared with the [collections.Bytes]
                   alias reaches method inference under the alias
                   name, while the methods are declared on
                   [List(u8)]; expand the alias so the self type
                   matches. [FixedBytes] is the fixed-storage
                   counterpart. *)
                match
                  List.map
                    (fun i ->
                      let name = i.Ast.name in
                      if String.length name > 0 && name.[0] = '\x00' then
                        String.sub name 1 (String.length name - 1)
                      else name)
                    path
                with
                | [ "collections"; (("Bytes" | "FixedBytes") as alias) ] ->
                    let owner =
                      if alias = "Bytes" then "List" else "FixedList"
                    in
                    {
                      Ast.tdesc =
                        Ast.Ty_applied
                          ( [ ident owner actual.Ast.tspan ],
                            [
                              {
                                Ast.tdesc =
                                  Ast.Ty_name [ ident "u8" actual.Ast.tspan ];
                                tspan = actual.Ast.tspan;
                              };
                            ] );
                      tspan = actual.Ast.tspan;
                    }
                | _ -> actual)
            | _ -> actual
        in
        match pat.tdesc with
        | Ast.Ty_name [ id ] when List.mem_assoc id.name t.ttype_params ->
            if not (List.mem_assoc id.name !bindings) then
              bindings := (id.name, actual) :: !bindings;
            true
        | Ast.Ty_applied (path, pargs) -> (
            let saved = st.env in
            st.env <- Some t;
            let pat_key =
              Option.map
                (fun u -> u.tkey)
                (template_of_path st (List.map (fun i -> i.Ast.name) path))
            in
            st.env <- saved;
            match actual.tdesc with
            | Ast.Ty_applied (apath, aargs)
              when List.length pargs = List.length aargs
                   && (pat_key
                       = Option.map
                           (fun u -> u.tkey)
                           (template_of_path st
                              (List.map (fun i -> i.Ast.name) apath))
                      || List.map (fun i -> i.Ast.name) path
                         = List.map (fun i -> i.Ast.name) apath) ->
                List.for_all2 match_ty pargs aargs
            | Ast.Ty_name [ id ] -> (
                match List.assoc_opt id.name st.struct_insts with
                | Some (tkey, targs)
                  when (pat_key = Some tkey
                       || [ tkey ] = List.map (fun i -> i.Ast.name) path)
                       && List.length pargs = List.length targs ->
                    List.for_all2 match_ty pargs targs
                | _ -> false)
            | _ -> false)
        | Ast.Ty_slice (pc, p) -> (
            match actual.tdesc with
            | Ast.Ty_slice (ac, a) -> pc = ac && match_ty p a
            | _ -> false)
        | Ast.Ty_optional p -> (
            match actual.tdesc with
            | Ast.Ty_optional a -> match_ty p a
            | _ -> false)
        | Ast.Ty_pointer p -> (
            match actual.tdesc with
            | Ast.Ty_pointer a -> match_ty p a
            | _ -> match_ty p actual)
        | Ast.Ty_fn psig -> (
            match actual.tdesc with
            | Ast.Ty_fn asig -> (
                List.length psig.params = List.length asig.params
                && List.for_all2
                     (fun (pp : Ast.param) (ap : Ast.param) ->
                       match (pp.pty, ap.pty) with
                       | Some pt, Some at -> match_ty pt at
                       | _ -> true)
                     psig.params asig.params
                &&
                match (psig.ret, asig.ret) with
                | Some pr, Some ar -> match_ty pr ar
                | _ -> true)
            | _ -> false)
        | Ast.Ty_tuple ps -> (
            match actual.tdesc with
            | Ast.Ty_tuple ats ->
                List.length ps = List.length ats
                && List.for_all2 match_ty ps ats
            | _ -> false)
        | Ast.Ty_union ps -> (
            match actual.tdesc with
            | Ast.Ty_union ats ->
                List.length ps = List.length ats
                && List.for_all2 match_ty ps ats
            | _ -> false)
        | _ -> encode_ty pat = encode_ty actual
      in
      let matched =
        match self_param with
        | Some { Ast.pty = Some pat; _ } ->
            (* A value-self method called on a [*T] receiver borrows
               through the pointer, the mirror of auto-ref for a [*T]
               self on a value receiver. The call rewrite below
               inserts the dereference; a type-parameter self keeps
               the pointer as its binding. *)
            let recv_ty =
              match (pat.Ast.tdesc, recv_ty.Ast.tdesc) with
              | Ast.Ty_pointer _, _ -> recv_ty
              | Ast.Ty_name [ id ], _ when List.mem_assoc id.name t.ttype_params
                ->
                  recv_ty
              | _, Ast.Ty_pointer inner ->
                  { inner with Ast.tspan = recv_ty.Ast.tspan }
              | _ -> recv_ty
            in
            match_ty pat recv_ty
        | _ -> false
      in
      if not matched then `No_match
      else
        let value_params =
          List.filter
            (fun (p : Ast.param) ->
              match p.pdesc with
              | Ast.Param_name id ->
                  id.name <> "self"
                  && not (List.mem_assoc id.name t.ttype_params)
              | _ -> false)
            t.tsig.params
        in
        let method_name =
          match String.split_on_char '$' t.tname with
          | _ :: _ as parts -> (
              match List.rev parts with last :: _ -> last | [] -> t.tname)
          | [] -> t.tname
        in
        let type_like (e : Ast.expr) : bool =
          match e.edesc with
          | Ast.Expr_type _ -> true
          | Ast.Expr_call (callee, _) -> (
              match path_of_expr callee with
              | Some path -> (
                  match List.rev path with
                  | last :: _ ->
                      String.length last > 0
                      && last.[0] >= 'A'
                      && last.[0] <= 'Z'
                  | [] -> false)
              | None -> false)
          | Ast.Expr_name path -> (
              match List.rev path with
              | last_id :: _ ->
                  let last = last_id.Ast.name in
                  List.mem last
                    [
                      "i8";
                      "i16";
                      "i32";
                      "i64";
                      "isize";
                      "u8";
                      "u16";
                      "u32";
                      "u64";
                      "usize";
                      "f32";
                      "f64";
                      "bool";
                      "char";
                      "str";
                      "void";
                    ]
                  || List.mem_assoc last st.structs
                  || List.mem_assoc last st.aliases
                  || String.length last > 0
                     && last.[0] >= 'A'
                     && last.[0] <= 'Z'
                     && not (List.mem_assoc last locals)
              | [] -> false)
          | _ -> false
        in
        if
          List.length args > List.length value_params
          && List.exists
               (fun (a : Ast.arg) -> type_like a.arg_expr)
               (List.filteri
                  (fun i _ -> i < List.length args - List.length value_params)
                  args)
        then (
          let param_name =
            match
              List.find_opt
                (fun (n, _) -> not (List.mem n t.tbinders))
                t.ttype_params
            with
            | Some (n, _) -> n
            | None -> (
                match t.ttype_params with (n, _) :: _ -> n | [] -> "T")
          in
          error st span
            ("type arguments are not passed at the call site; `" ^ param_name
           ^ "` is inferred from the arguments, or annotate the binding");
          `Failed)
        else
          let arg_ty (e : Ast.expr) : Ast.ty option =
            let named name = Some (ty_name name e.espan) in
            match e.edesc with
            | Ast.Expr_closure (sig_, _) ->
                Some { Ast.tdesc = Ast.Ty_fn sig_; tspan = e.espan }
            | Ast.Expr_name [ id ] ->
                Option.map (subst_ty subst) (List.assoc_opt id.name locals)
            | Ast.Expr_literal lit -> (
                match lit.Ast.lkind with
                | Ast.Lit_int -> named "i32"
                | Ast.Lit_float -> named "f64"
                | Ast.Lit_string | Ast.Lit_raw_string | Ast.Lit_fenced_string ->
                    named "str"
                | Ast.Lit_char -> named "char"
                | Ast.Lit_bool -> named "bool")
            | Ast.Expr_unary (Ast.Neg, inner) -> (
                match inner.edesc with
                | Ast.Expr_literal { Ast.lkind = Ast.Lit_int; _ } -> named "i32"
                | Ast.Expr_literal { Ast.lkind = Ast.Lit_float; _ } ->
                    named "f64"
                | _ -> receiver_ty ops st subst locals e)
            | Ast.Expr_record (Some path, _) ->
                Some { Ast.tdesc = Ast.Ty_name path; tspan = e.espan }
            | _ -> receiver_ty ops st subst locals e
          in
          let unnamed = ref 0 in
          List.iter
            (fun (a : Ast.arg) ->
              let param =
                match a.arg_name with
                | Some nid ->
                    List.find_opt
                      (fun (p : Ast.param) ->
                        match p.pdesc with
                        | Ast.Param_name id -> id.name = nid.name
                        | _ -> false)
                      value_params
                | None ->
                    let p = List.nth_opt value_params !unnamed in
                    incr unnamed;
                    p
              in
              match param with
              | Some p -> (
                  match (p.pty, arg_ty a.arg_expr) with
                  | Some pat, Some actual -> ignore (match_ty pat actual)
                  | _ -> ())
              | None -> ())
            args;
          (match (expected, t.tsig.ret) with
          | Some expected_ty, Some ret_ty -> (
              if not (match_ty ret_ty expected_ty) then
                (* [U] returned as [U | E] against an annotated
                   payload, or the reverse. *)
                match expected_ty.tdesc with
                | Ast.Ty_union members ->
                    List.iter
                      (fun m ->
                        if
                          not
                            (List.for_all
                               (fun (n, _) -> List.mem_assoc n !bindings)
                               t.ttype_params)
                        then ignore (match_ty ret_ty m))
                      members
                | _ -> ())
          | _ -> ());
          let unbound =
            List.filter
              (fun (pname, _) -> not (List.mem_assoc pname !bindings))
              t.ttype_params
          in
          if unbound <> [] then (
            let pname = fst (List.hd unbound) in
            let rec mentions name (ty : Ast.ty) : bool =
              match ty.tdesc with
              | Ast.Ty_name [ id ] -> id.name = name
              | Ast.Ty_applied (_, args) -> List.exists (mentions name) args
              | Ast.Ty_pointer t | Ast.Ty_optional t | Ast.Ty_many_pointer t ->
                  mentions name t
              | Ast.Ty_slice (_, t) -> mentions name t
              | Ast.Ty_tuple ts | Ast.Ty_union ts ->
                  List.exists (mentions name) ts
              | _ -> false
            in
            let in_params =
              List.exists
                (fun (p : Ast.param) ->
                  match p.pty with
                  | Some ty -> mentions pname ty
                  | None -> false)
                value_params
            in
            error st span
              (if in_params then
                 "cannot infer `" ^ pname ^ "` for `" ^ method_name
                 ^ "` from the arguments; annotate the binding or pass a value \
                    whose type fixes it"
               else
                 "cannot infer `" ^ pname ^ "` for `" ^ method_name
                 ^ "`; it appears only in the return type, so annotate the \
                    binding");
            `Failed)
          else
            let targs =
              List.map
                (fun (pname, _) -> List.assoc pname !bindings)
                t.ttype_params
            in
            let score =
              match t.towner with
              | Some owner ->
                  Typeck_method_pattern.specificity_score t.tbinders owner
              | None -> 0
            in
            `Matched (targs, args, score)
