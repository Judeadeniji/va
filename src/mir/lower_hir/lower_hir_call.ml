open Va_base
open Va_hir
module B = Lower_hir_builder

let zero = Lower_hir_coerce.zero
let coerce = Lower_hir_coerce.coerce

let reorder_args params args values =
  if not (List.exists (fun a -> a.Hir.aname <> None) args) then (values, [])
  else
    let fixed = List.filter (fun (_, _, rest) -> not rest) params in
    let slots = Array.make (List.length fixed) None in
    let extras = ref [] in
    let next_free () =
      let rec go i =
        if i >= Array.length slots then None
        else if slots.(i) = None then Some i
        else go (i + 1)
      in
      go 0
    in
    List.iter2
      (fun a v ->
        let idx =
          match a.Hir.aname with
          | Some name ->
              let rec find i = function
                | [] -> None
                | (pname, _, _) :: rest ->
                    if pname = Some name then Some i else find (i + 1) rest
              in
              find 0 fixed
          | None -> next_free ()
        in
        match idx with
        | Some i when slots.(i) = None -> slots.(i) <- Some v
        | _ -> extras := v :: !extras)
      args values;
    let ordered =
      Array.fold_right
        (fun slot acc -> match slot with Some v -> v :: acc | None -> acc)
        slots []
    in
    (ordered, List.rev !extras)

(* Coerce evaluated arguments to declared parameter types (error-union
   and optional wrapping, slice coercion) at call boundaries. *)
let coerce_args st span params values =
  let rec go params values =
    match (params, values) with
    | [], _ -> values
    | (_, ty, true) :: prest, v :: rest ->
        (* By here the rest argument is one slice value: either the
           materialized trailing arguments or a spread array/slice.
           Coercing it to the element type would hand the callee a
           scalar where it expects (ptr, len). *)
        coerce st v ty span :: go prest rest
    | (_, Hir.Ty_invalid, false) :: prest, v :: rest -> v :: go prest rest
    | (_, ty, false) :: prest, v :: rest -> coerce st v ty span :: go prest rest
    | _ :: _, [] -> []
  in
  go params values

let scope_call_name callee =
  match callee.Hir.edesc with
  | Hir.Expr_name [ "thread"; "scope" ] -> true
  | Hir.Expr_field (_, "scope") -> true
  | _ -> false

let synthetic_call name span =
  {
    Hir.ety = Hir.Ty_void;
    edesc =
      Hir.Expr_call
        ( Hir.Call_normal,
          {
            Hir.ety =
              Hir.Ty_fn
                {
                  Hir.params = [];
                  ret = Hir.Ty_void;
                  variadic = false;
                  comptime_params = [];
                };
            edesc = Hir.Expr_name [ "thread"; name ];
            espan = span;
          },
          [] );
    espan = span;
  }

let rec lower_call ~addr_of_expr ops st e kind callee args =
  let span = e.Hir.espan in
  let bool_const value =
    B.emit_value st "is_unix" Hir.Ty_bool Mir.Prov_static
      (Mir.Const (Hir.Lit_bool, if value then "true" else "false"))
      span
  in
  match callee.Hir.edesc with
  | Hir.Expr_name [ "builtin"; "os"; "is_unix" ] ->
      bool_const (Target.is_unix st.B.target.Target.os)
  | Hir.Expr_field (receiver, "is_unix")
    when receiver.Hir.ety = Hir.Ty_named [ "builtin"; "Os" ] -> (
      match receiver.Hir.edesc with
      | Hir.Expr_name [ "builtin"; "os" ] ->
          bool_const (Target.is_unix st.B.target.Target.os)
      | _ ->
          let rv = ops.B.expr st receiver in
          let test variant =
            B.emit_value st "is_unix" Hir.Ty_bool Mir.Prov_unknown
              (Mir.Discriminant (rv, [ variant ]))
              span
          in
          let linux = test "linux" in
          let macos = test "macos" in
          let either =
            B.emit_value st "is_unix" Hir.Ty_bool Mir.Prov_unknown
              (Mir.Binary (Va_syntax.Ast.Or, linux, macos, false))
              span
          in
          B.emit_value st "is_unix" Hir.Ty_bool Mir.Prov_unknown
            (Mir.Binary (Va_syntax.Ast.Or, either, test "freebsd", false))
            span)
  | _ -> (
      if scope_call_name callee then
        match args with
        | [ { Hir.aexpr = { Hir.edesc = Hir.Expr_block block; _ }; _ } ] ->
            (* Block scope runs inline in the caller: enter the registry,
           run the block, and join children on every exit path via a
           defer-style cleanup entry. *)
            ignore (ops.B.expr st (synthetic_call "scope_enter" span));
            B.register_defer st (synthetic_call "scope_exit" span) false;
            let result = ops.B.block_value st block in
            (match st.B.defers with
            | _ :: rest -> st.B.defers <- rest
            | [] -> ());
            if not (B.is_terminated st) then
              ignore (ops.B.expr st (synthetic_call "scope_exit" span));
            result
        | [ { Hir.aexpr = { Hir.edesc = Hir.Expr_closure _; _ }; _ } ] ->
            st.B.next_closure_scope <- true;
            lower_plain_call ~addr_of_expr ops st e kind callee args
        | _ -> lower_plain_call ~addr_of_expr ops st e kind callee args
      else
        match kind with
        | Hir.Call_conversion -> (
            let values = List.map (fun a -> ops.B.expr st a.Hir.aexpr) args in
            match values with
            | [ v ] ->
                B.emit_value st "convert" e.Hir.ety v.Mir.vprov
                  (Mir.Convert (v, e.Hir.ety))
                  span
            | _ -> zero st e.Hir.ety span)
        | Hir.Call_method -> (
            match callee.Hir.edesc with
            | Hir.Expr_field
                ( ({
                     Hir.edesc =
                       Hir.Expr_field
                         ({ Hir.edesc = Hir.Expr_name [ "io" ]; _ }, stream);
                     _;
                   } as receiver),
                  method_name )
              when List.mem stream [ "stdout"; "stderr" ]
                   && List.mem method_name [ "write"; "flush" ] -> (
                ignore receiver;
                let fd = if stream = "stderr" then 2 else 1 in
                let rest_args =
                  match args with _ :: rest -> rest | [] -> []
                in
                match
                  Lower_hir_fmt.lower_writer_method ops st e ~fd ~method_name
                    rest_args
                with
                | Some v -> v
                | None -> zero st e.Hir.ety span)
            | Hir.Expr_field (receiver, method_name) ->
                (* Receiver adjustment (D-FUN-6): auto-ref for *T self,
             auto-deref for value self on a pointer receiver. *)
                let self_ty =
                  match callee.Hir.ety with
                  | Hir.Ty_fn fn_ty -> (
                      match fn_ty.Hir.params with
                      | (_, t, _) :: _ -> Some t
                      | [] -> None)
                  | _ -> None
                in
                let rv =
                  match (self_ty, receiver.Hir.ety) with
                  | Some (Hir.Ty_pointer _), Hir.Ty_pointer _ ->
                      ops.B.expr st receiver
                  | Some (Hir.Ty_pointer _), _ -> (
                      match addr_of_expr ops st receiver with
                      | Some addr -> addr
                      | None -> ops.B.expr st receiver)
                  | Some t, Hir.Ty_pointer inner when t = inner ->
                      let pv = ops.B.expr st receiver in
                      B.emit_value st "deref" t pv.Mir.vprov (Mir.Load_ptr pv)
                        span
                  | _ -> ops.B.expr st receiver
                in
                (* HIR method args include the receiver first; rv is the
             adjusted receiver, so skip the unadjusted copy. *)
                let rest_args =
                  match args with _ :: rest -> rest | [] -> []
                in
                let evaluated =
                  List.map (fun a -> ops.B.expr st a.Hir.aexpr) rest_args
                in
                let ordered, extras =
                  match callee.Hir.ety with
                  | Hir.Ty_fn fn_ty -> (
                      match fn_ty.Hir.params with
                      | _ :: tail -> reorder_args tail rest_args evaluated
                      | [] -> (evaluated, []))
                  | _ -> (evaluated, [])
                in
                let values =
                  match callee.Hir.ety with
                  | Hir.Ty_fn fn_ty ->
                      (* Built-in method types list only the explicit
                   parameters; the receiver is not among them and must
                   not be coerced into the first parameter. *)
                      let params =
                        if
                          List.length fn_ty.Hir.params
                          = List.length ordered + List.length extras
                        then (None, rv.Mir.vty, false) :: fn_ty.Hir.params
                        else fn_ty.Hir.params
                      in
                      coerce_args st span params (rv :: (ordered @ extras))
                  | _ -> rv :: (ordered @ extras)
                in
                let fn_path =
                  match String.split_on_char '\x00' method_name with
                  | [ module_id; name ] -> [ module_id; name ]
                  | _ -> [ method_name ]
                in
                let fn_ref =
                  B.emit_value st method_name callee.Hir.ety Mir.Prov_static
                    (Mir.Fn_ref fn_path) span
                in
                let prov =
                  if Mir.is_backdrop_ty e.Hir.ety then
                    Mir.Prov_backdrop_stack st.B.depth
                  else Mir.Prov_unknown
                in
                B.emit_value st "call" e.Hir.ety prov
                  (Mir.Call (fn_ref, values, Mir.Call_method))
                  span
            | _ -> lower_plain_call ~addr_of_expr ops st e kind callee args)
        | Hir.Call_fmt -> Lower_hir_fmt.lower_fmt ops st e callee args
        | Hir.Call_normal | Hir.Call_extern ->
            lower_plain_call ~addr_of_expr ops st e kind callee args)

and lower_plain_call ~addr_of_expr ops st e kind callee args =
  let span = e.Hir.espan in
  (* A named function in direct callee position keeps the plain
     calling convention; only a named function used as a value gets
     the closure { fn, env } convention via Fn_value thunks. *)
  let callee_v =
    match callee.Hir.edesc with
    | Hir.Expr_name [ name ] when List.mem name st.B.fn_names ->
        B.emit_value st name callee.Hir.ety Mir.Prov_static
          (Mir.Fn_ref [ name ]) span
    | Hir.Expr_name path
      when (match callee.Hir.ety with Hir.Ty_fn _ -> true | _ -> false)
           && List.length path > 1 ->
        B.emit_value st "fn" callee.Hir.ety Mir.Prov_static (Mir.Fn_ref path)
          span
    | Hir.Expr_field (base, field) -> (
        match base.Hir.ety with
        | Hir.Ty_module path ->
            B.emit_value st field callee.Hir.ety Mir.Prov_static
              (Mir.Fn_ref [ path; field ])
              span
        | _ -> ops.B.expr st callee)
    | _ -> ops.B.expr st callee
  in
  (* Rest parameters (D-FUN-5): materialize trailing arguments as a
     caller-stack array passed as a slice. A spread argument already
     is that slice (or an array coerced to one), passed directly. *)
  let values =
    match callee.Hir.ety with
    | Hir.Ty_fn fn_ty
      when List.exists (fun (_, _, rest) -> rest) fn_ty.Hir.params -> (
        let evaluated = List.map (fun a -> ops.B.expr st a.Hir.aexpr) args in
        let rest_ty =
          match List.find_opt (fun (_, _, rest) -> rest) fn_ty.Hir.params with
          | Some (_, ty, _) -> ty
          | None -> Hir.Ty_invalid
        in
        let spread =
          List.find_opt
            (fun (a, _) -> a.Hir.aspread)
            (List.combine args evaluated)
        in
        match spread with
        | Some (_, spread_value) ->
            let fixed_params =
              List.filter (fun (_, _, rest) -> not rest) fn_ty.Hir.params
            in
            let fixed_pairs =
              List.filter
                (fun (a, _) -> not a.Hir.aspread)
                (List.combine args evaluated)
            in
            let ordered, extras =
              reorder_args fixed_params (List.map fst fixed_pairs)
                (List.map snd fixed_pairs)
            in
            ordered @ extras @ [ coerce st spread_value rest_ty span ]
        | None ->
            let fixed_values, rest_values =
              if List.exists (fun a -> a.Hir.aname <> None) args then
                reorder_args fn_ty.Hir.params args evaluated
              else
                let fixed =
                  List.length
                    (List.filter
                       (fun (_, _, rest) -> not rest)
                       fn_ty.Hir.params)
                in
                let rec split n xs =
                  if n = 0 then ([], xs)
                  else
                    match xs with
                    | [] -> ([], [])
                    | x :: rest ->
                        let a, b = split (n - 1) rest in
                        (x :: a, b)
                in
                split fixed evaluated
            in
            let elem_ty =
              match
                List.find_opt (fun (_, _, rest) -> rest) fn_ty.Hir.params
              with
              | Some (_, Hir.Ty_slice (elem, _), _) -> elem
              | Some (_, t, _) -> t
              | None -> Hir.Ty_invalid
            in
            let array_ty =
              Hir.Ty_array (Some (List.length rest_values), elem_ty)
            in
            let agg =
              B.emit_value st "rest" array_ty Mir.Prov_unknown
                (Mir.Aggregate (Mir.Agg_array, rest_values))
                span
            in
            let slice = coerce st agg (Hir.Ty_slice (elem_ty, true)) span in
            fixed_values @ [ slice ])
    | Hir.Ty_fn fn_ty ->
        let evaluated = List.map (fun a -> ops.B.expr st a.Hir.aexpr) args in
        let ordered, extras = reorder_args fn_ty.Hir.params args evaluated in
        ordered @ extras
    | _ -> List.map (fun a -> ops.B.expr st a.Hir.aexpr) args
  in
  let values =
    match callee.Hir.ety with
    | Hir.Ty_fn fn_ty -> coerce_args st span fn_ty.Hir.params values
    | _ -> values
  in
  let call_kind =
    match kind with
    | Hir.Call_extern -> Mir.Call_extern
    | Hir.Call_method -> Mir.Call_method
    | Hir.Call_normal | Hir.Call_conversion | Hir.Call_fmt -> (
        match callee.Hir.edesc with
        | Hir.Expr_name [ name ] when List.mem name st.B.fn_names ->
            Mir.Call_direct
        | Hir.Expr_name _ -> Mir.Call_indirect
        | Hir.Expr_field (base, _) -> (
            match base.Hir.ety with
            | Hir.Ty_module _ -> Mir.Call_direct
            | _ -> Mir.Call_indirect)
        | _ -> Mir.Call_indirect)
  in
  let prov =
    if Mir.is_backdrop_ty e.Hir.ety then
      match callee.Hir.edesc with
      | Hir.Expr_field (base, "root") -> (
          match base.Hir.ety with
          | Hir.Ty_module _ -> Mir.Prov_static
          | _ -> Mir.Prov_backdrop_stack st.B.depth)
      | Hir.Expr_name [ "backdrop"; "root" ] -> Mir.Prov_static
      | _ -> Mir.Prov_backdrop_stack st.B.depth
    else Mir.Prov_unknown
  in
  B.emit_value st "call" e.Hir.ety prov
    (Mir.Call (callee_v, values, call_kind))
    span
