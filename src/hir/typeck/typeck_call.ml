open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

let check_args_against = Typeck_call_args.check_against

(* Pointer receiver rules: the receiver must be a place the caller
   may mutate. A const binding (or a field of one) cannot be mutated
   through a method, and a temporary has no storage to mutate. *)
let check_pointer_receiver ctx env span method_name (recv : Ast.expr)
    ~check_expr =
  let rec const_root through_index (e : Ast.expr) : string option =
    match e.edesc with
    | Ast.Expr_field (inner, _) -> (
        let inner_ty =
          (check_expr { ctx with diags = ref [] } env ~expected:None inner
            : Hir.expr)
            .ety
        in
        match inner_ty with
        | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ -> None
        | _ -> const_root through_index inner)
    | Ast.Expr_index (inner, _) | Ast.Expr_slice (inner, _, _, _) -> (
        let inner_ty =
          (check_expr { ctx with diags = ref [] } env ~expected:None inner
            : Hir.expr)
            .ety
        in
        match inner_ty with
        | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_slice (_, false) ->
            None
        | _ -> const_root true inner)
    | Ast.Expr_unary (Ast.Deref, _) -> None
    | Ast.Expr_propagate inner -> const_root through_index inner
    | Ast.Expr_name [ id ] -> (
        match Name_res.lookup env id.name with
        | Some sym
          when (not sym.smutable)
               && (sym.skind = Name_res.Local
                  || sym.skind = Name_res.Module_binding
                  || (sym.skind = Name_res.Param && not through_index)) ->
            Some id.name
        | _ -> None)
    | _ -> None
  in
  let rec is_place (e : Ast.expr) : bool =
    match e.edesc with
    | Ast.Expr_name [ _ ]
    | Ast.Expr_field _ | Ast.Expr_index _ | Ast.Expr_slice _
    | Ast.Expr_unary (Ast.Deref, _) ->
        true
    | Ast.Expr_propagate inner -> is_place inner
    | _ -> false
  in
  if not (is_place recv) then
    error ctx "E0324" span
      ("`" ^ method_name
     ^ "` takes a pointer receiver, so it cannot be called on a temporary; \
        bind the value first, for example `var value = ...`, then call `"
     ^ method_name ^ "` on `value`")
  else
    match const_root false recv with
    | Some name ->
        error ctx "E0324" span
          ("`" ^ method_name ^ "` takes a pointer receiver and may mutate `"
         ^ name ^ "`, but `" ^ name ^ "` is a `const` binding; declare it `var "
         ^ name ^ "` if it should change")
    | None -> ()

let rec check checker ctx env ~expected (callee : Ast.expr) args span
    ~check_expr =
  Typeck_mem_gate.check_call ctx env callee args span;
  match Typeck_call_fmt.is_fmt_callee ctx env callee with
  | Some member ->
      Typeck_call_fmt.check_fmt checker ctx env member args span ~check_expr
  | None -> (
      match Typeck_call_fmt.conversion_target ctx env callee with
      | Some target_ty -> (
          match args with
          | [ arg ] ->
              let harg = check_expr ctx env ~expected:None arg.arg_expr in
              Typeck_call_fmt.conversion_ok ctx span harg.ety target_ty;
              (* Redundant cast: the value already has the target
                 type. Literal casts pin a type and stay quiet, and
                 a cast inside a generic instantiation (mangled
                 current item) may be a real conversion for another
                 instantiation, so it stays quiet too. *)
              let literal_arg =
                match arg.arg_expr.edesc with
                | Ast.Expr_literal _ -> true
                | Ast.Expr_unary (Ast.Neg, { Ast.edesc = Ast.Expr_literal _; _ })
                  ->
                    true
                | _ -> false
              in
              if
                (not literal_arg)
                && T.ty_equal harg.ety target_ty
                && (not (String.contains ctx.current_item '$'))
                && not
                     (List.mem "redundant_cast" ctx.allowed_warnings
                     || List.mem "lint" ctx.allowed_warnings)
              then
                lint_error ctx "W0012" span
                  ~fix:
                    {
                      Va_base.Diagnostic.fix_title = "Remove redundant cast";
                      fix_span = span;
                      fix_text = None;
                      fix_from_span = Some arg.arg_expr.espan;
                    }
                  (Printf.sprintf
                     "redundant cast: this value already has type `%s`, so the \
                      cast does nothing; remove it"
                     (match callee.edesc with
                     | Ast.Expr_name path ->
                         String.concat "."
                           (List.map (fun (id : Ast.ident) -> id.name) path)
                     | _ -> Hir_pp.ty_to_string target_ty));
              let hcallee =
                Typeck_call_fmt.mk Hir.Ty_type (Hir.Expr_type target_ty)
                  callee.espan
              in
              Typeck_call_fmt.mk target_ty
                (Hir.Expr_call
                   ( Hir.Call_conversion,
                     hcallee,
                     [
                       {
                         Hir.aname = None;
                         aspread = false;
                         aexpr = harg;
                         aspan = arg.arg_span;
                       };
                     ] ))
                span
          | _ ->
              error ctx "E0302" span "conversion T(x) takes one argument";
              Typeck_call_fmt.mk target_ty Hir.Expr_invalid span)
      | None ->
          (* error.Context(...) constructor (D-ERR-6) *)
          let is_error_context =
            match callee.edesc with
            | Ast.Expr_name [ a; b ] -> a.name = "error" && b.name = "Context"
            | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ a ]; _ }, b) ->
                a.name = "error" && b.name = "Context"
            | _ -> false
          in
          if is_error_context then
            let hargs =
              List.map
                (fun (a : Ast.arg) ->
                  {
                    Hir.aname = None;
                    aspread = false;
                    aexpr = check_expr ctx env ~expected:None a.arg_expr;
                    aspan = a.arg_span;
                  })
                args
            in
            Typeck_call_fmt.mk Hir.Ty_error
              (Hir.Expr_call
                 ( Hir.Call_normal,
                   Typeck_call_fmt.mk Hir.Ty_error
                     (Hir.Expr_name [ "error"; "Context" ])
                     callee.espan,
                   hargs ))
              span
          else
            check_general checker ctx env ~expected callee args span ~check_expr
      )

and assoc_of_path ctx env span path (id : Ast.ident) args ~check_expr =
  match path with
  | Some path
    when match List.rev path with
         | variant :: enum_name :: _ -> (
             match T.enum_variants ctx [ enum_name ] with
             | Some (_, variants) ->
                 List.exists
                   (fun (v : Hir.variant) -> v.vname = variant)
                   variants
             | None -> false)
         | _ -> false ->
      let enum_name = match List.rev path with _ :: e :: _ -> e | _ -> "" in
      error ctx "E0324" span
        ("call `" ^ id.name ^ "` on a `" ^ enum_name
       ^ "` value, not on the variant path");
      Some (Typeck_call_fmt.mk Hir.Ty_invalid Hir.Expr_invalid span)
  | Some path when path <> [] -> (
      let owner = match List.rev path with x :: _ -> x | [] -> "" in
      let symbol = owner ^ "$" ^ id.name in
      let local =
        match Name_res.lookup_module env symbol with
        | Some sym -> (
            match sym.sty with
            | Hir.Ty_fn fn_ty
              when not
                     (match fn_ty.Hir.params with
                     | (Some "self", _, _) :: _ -> true
                     | _ -> false) ->
                Some
                  ( Hir.Expr_name [ symbol ],
                    fn_ty,
                    sym.skind = Name_res.Unsafe_fn )
            | Hir.Ty_fn _ ->
                (* Receiver method called on the type. Only when
                         the head really names the owner type, not a
                         module or a value. *)
                if
                  List.exists (fun (n, _, _) -> n = owner) ctx.decls.structs
                  || List.exists (fun (n, _, _, _) -> n = owner) ctx.decls.enums
                  || List.mem_assoc owner ctx.decls.aliases
                then (
                  error ctx "E0324" span
                    ("`" ^ id.name ^ "` is a receiver method on `" ^ owner
                   ^ "`; call it on a value, for example `value." ^ id.name
                   ^ "(...)`, not on the type");
                  Some
                    ( Hir.Expr_name [ symbol ],
                      {
                        Hir.params = [];
                        ret = Hir.Ty_invalid;
                        variadic = false;
                        comptime_params = [];
                      },
                      false ))
                else None
            | _ -> None)
        | None -> None
      in
      let local =
        match local with
        | Some _ as found -> found
        | None ->
            (* Owner defined in an imported module:
                     [collections.FixedString.on_buf(...)] or through a type
                     alias. The backing symbol lives in the defining
                     module's members. *)
            let candidates =
              match path with
              | alias :: _ :: _ -> (
                  match List.assoc_opt alias ctx.module_ids with
                  | Some canonical -> [ canonical ]
                  | None -> [ alias ])
              | _ -> List.map fst ctx.user_modules
            in
            List.find_map
              (fun module_id ->
                (* Carry the defining module's canonical identity
                         into HIR, not the import literal key the
                         member was found under. *)
                let module_id =
                  Option.value
                    (List.assoc_opt module_id ctx.module_ids)
                    ~default:module_id
                in
                match List.assoc_opt module_id ctx.user_modules with
                | None -> None
                | Some members -> (
                    match
                      List.find_opt
                        (fun (m : Hir.member) -> m.mem_name = symbol)
                        members
                    with
                    | Some m -> (
                        match (m.mem_ty, m.mem_vis) with
                        | Hir.Ty_fn fn_ty, Hir.Pub
                          when not
                                 (match fn_ty.Hir.params with
                                 | (Some "self", _, _) :: _ -> true
                                 | _ -> false) ->
                            Some
                              ( Hir.Expr_field
                                  ( Typeck_call_fmt.mk (Hir.Ty_module module_id)
                                      (Hir.Expr_name [ module_id ]) span,
                                    symbol ),
                                fn_ty,
                                m.mem_unsafe )
                        | _ -> None)
                    | None -> None))
              candidates
      in
      let local =
        match local with
        | Some _ as found -> found
        | None ->
            if
              List.exists
                (fun (name, has_self, _) -> name = symbol && has_self)
                ctx.local_methods
              && (List.exists (fun (n, _, _) -> n = owner) ctx.decls.structs
                 || List.exists (fun (n, _, _, _) -> n = owner) ctx.decls.enums
                 || List.mem_assoc owner ctx.decls.aliases)
            then (
              error ctx "E0324" span
                ("`" ^ id.name ^ "` is a receiver method on `" ^ owner
               ^ "`; call it on a value, for example `value." ^ id.name
               ^ "(...)`, not on the type");
              Some
                ( Hir.Expr_name [ symbol ],
                  {
                    Hir.params = [];
                    ret = Hir.Ty_invalid;
                    variadic = false;
                    comptime_params = [];
                  },
                  false ))
            else None
      in
      match local with
      | Some (callee_desc, fn_ty, is_unsafe) ->
          if is_unsafe && ctx.unsafe_depth = 0 then
            error ctx "E0400" span
              ("call to unsafe method `" ^ id.name
             ^ "` requires an unsafe block");
          let hargs =
            check_args_against ctx env span fn_ty args ~check_expr
              ~skip_first:false
          in
          Some
            (Typeck_call_fmt.mk fn_ty.Hir.ret
               (Hir.Expr_call
                  ( Hir.Call_normal,
                    Typeck_call_fmt.mk (Hir.Ty_fn fn_ty) callee_desc span,
                    hargs ))
               span)
      | None -> None)
  | _ -> None

and check_general checker ctx env ~expected callee args span ~check_expr =
  ignore expected;
  (* Associated form [Owner.name(args)] for a non-generic
     owner-qualified definition without a receiver. Generic
     associated forms are rewritten during generic expansion. *)
  let assoc_attempt =
    match callee.edesc with
    | Ast.Expr_field (recv, id) ->
        let rec flatten (e : Ast.expr) =
          match e.edesc with
          | Ast.Expr_name path -> Some (List.map (fun i -> i.Ast.name) path)
          | Ast.Expr_field (base, field) ->
              Option.map (fun p -> p @ [ field.name ]) (flatten base)
          | _ -> None
        in
        let path = flatten recv in
        assoc_of_path ctx env span path id args ~check_expr
    | Ast.Expr_name path when List.length path >= 2 -> (
        match List.rev path with
        | id :: rest_rev ->
            assoc_of_path ctx env span
              (Some (List.map (fun i -> i.Ast.name) (List.rev rest_rev)))
              id args ~check_expr
        | [] -> None)
    | _ -> None
  in
  match assoc_attempt with
  | Some result -> result
  | None -> (
      (* Method sugar: recv.method(args) *)
      let method_attempt =
        match callee.edesc with
        | Ast.Expr_field (recv, id) -> (
            let hrecv = check_expr ctx env ~expected:None recv in
            Typeck_mem_gate.check_invalidation_method ctx hrecv.ety id.name span;
            match hrecv.ety with
            | Hir.Ty_module _ -> None
            | recv_ty
              when match recv_ty with
                   | Hir.Ty_named path -> (
                       match T.struct_fields ctx path with
                       | Some fields ->
                           List.exists
                             (fun f ->
                               f.Hir.fname = id.name
                               &&
                               match f.Hir.fty with
                               | Hir.Ty_fn _ -> true
                               | _ -> false)
                             fields
                       | None -> false)
                   | Hir.Ty_record fields ->
                       List.exists
                         (fun (n, ty, _) ->
                           n = id.name
                           && match ty with Hir.Ty_fn _ -> true | _ -> false)
                         fields
                   | _ -> false ->
                (* A function-typed field is called as a value, not a method. *)
                None
            | recv_ty -> (
                (* A pointer-receiver method implicitly takes the
               receiver's address; that must not reach into an
               optional payload. *)
                let check_receiver (fn_ty : Hir.fn_ty) =
                  (match fn_ty.Hir.params with
                  | (Some "self", Hir.Ty_pointer _, _) :: _
                    when not
                           (match recv_ty with
                           | Hir.Ty_pointer _ -> true
                           | _ -> false) ->
                      check_pointer_receiver ctx env span id.name recv
                        ~check_expr
                  | _ -> ());
                  match fn_ty.Hir.params with
                  | (_, self_ty, _) :: _
                    when self_ty = Hir.Ty_pointer recv_ty
                         && through_optional recv ->
                      error_pointer_into_optional ctx recv.espan
                  | (_, self_ty, _) :: _ when self_ty = Hir.Ty_pointer recv_ty
                    -> (
                      match
                        union_payload_place ctx env ~root_counts:true recv
                      with
                      | Some kind ->
                          error_pointer_into_union ctx recv.espan kind
                      | None -> ())
                  | _ -> ()
                in
                (* Receiver/self identity across a package split: the
                   method's self type is spelled bare in its defining
                   module ([Writer] in io/src/core.va) while the
                   receiver carries the qualified identity
                   ([core.Writer] or [io.Writer] through the entry).
                   The owner name plus the defining module's package
                   identity decide; a same-named owner in another
                   package does not match. *)
                let self_matches module_id self_ty =
                  T.assignable ctx recv_ty self_ty
                  || self_ty = Hir.Ty_pointer recv_ty
                  || recv_ty = Hir.Ty_pointer self_ty
                  ||
                  let owner_of = function
                    | Hir.Ty_named [ owner ] -> Some (None, owner)
                    | Hir.Ty_pointer (Hir.Ty_named [ owner ]) ->
                        Some (None, owner)
                    | Hir.Ty_named [ head; owner ] -> Some (Some head, owner)
                    | Hir.Ty_pointer (Hir.Ty_named [ head; owner ]) ->
                        Some (Some head, owner)
                    | _ -> None
                  in
                  let module_id =
                    Option.value
                      (List.assoc_opt module_id ctx.module_ids)
                      ~default:module_id
                  in
                  (* A head names the defining module when it resolves
                     to it, is its package entry identity, or is another
                     module of the same standard library package. A bare
                     owner is the defining module's own spelling. *)
                  let head_matches = function
                    | None -> true
                    | Some head -> (
                        let canonical = T.module_id_of_alias ctx head in
                        canonical = module_id
                        || String.starts_with ~prefix:(canonical ^ "/")
                             module_id
                        ||
                        match
                          ( String.split_on_char '/' canonical,
                            String.split_on_char '/' module_id )
                        with
                        | pkg :: _ :: _, pkg2 :: _ :: _
                          when pkg = pkg2 && T.is_stdlib_module pkg ->
                            true
                        | _ -> false)
                  in
                  match (owner_of self_ty, owner_of recv_ty) with
                  | Some (self_head, owner), Some (recv_head, recv_owner) ->
                      owner = recv_owner && head_matches self_head
                      && head_matches recv_head
                  | _ -> false
                in
                (* A real imported method wins over the compiler surface
               table (backdrop/thread packages now define theirs). *)
                let has_cross_module_method =
                  List.exists
                    (fun (module_id, members) ->
                      List.exists
                        (fun (m : Hir.member) ->
                          match (m.mem_kind, m.mem_ty, m.mem_vis) with
                          | Hir.Member_fn, Hir.Ty_fn fn_ty, Hir.Pub
                            when m.mem_name = id.name
                                 || String.ends_with ~suffix:("$" ^ id.name)
                                      m.mem_name -> (
                              match fn_ty.Hir.params with
                              | (Some "self", self_ty, _) :: _ ->
                                  self_matches module_id self_ty
                              | _ -> false)
                          | _ -> false)
                        members)
                    ctx.user_modules
                in
                match
                  if has_cross_module_method then None
                  else T.method_ty ctx recv_ty id.name
                with
                | Some (Hir.Ty_fn fn_ty) ->
                    check_receiver fn_ty;
                    let hargs =
                      {
                        Hir.aname = None;
                        aspread = false;
                        aexpr = hrecv;
                        aspan = recv.espan;
                      }
                      :: check_args_against ctx env span fn_ty args ~check_expr
                           ~skip_first:false
                    in
                    Some
                      (Typeck_call_fmt.mk fn_ty.Hir.ret
                         (Hir.Expr_call
                            ( Hir.Call_method,
                              Typeck_call_fmt.mk (Hir.Ty_fn fn_ty)
                                (Hir.Expr_field (hrecv, id.name))
                                callee.espan,
                              hargs ))
                         span)
                | Some _ | None -> (
                    (* Free function with self first parameter (D-FUN-4/6).
                   When several owners in one module share a method
                   name ([allocator], [reset], [deinit]) the defining
                   functions cannot all carry that name, so a
                   method-only definition is not [pub] and
                   prefixed by owner ([arena_reset]); the receiver
                   type selects it, here and across modules. The
                   prefixed name is not a public free function. *)
                    let local_candidate =
                      let matches ~require_self (sym : Name_res.symbol) =
                        match sym.sty with
                        | Hir.Ty_fn fn_ty -> (
                            match fn_ty.Hir.params with
                            | (pname, self_ty, _) :: _
                              when ((not require_self) || pname = Some "self")
                                   && (T.assignable ctx recv_ty self_ty
                                      || self_ty = Hir.Ty_pointer recv_ty
                                      || recv_ty = Hir.Ty_pointer self_ty) ->
                                Some
                                  ( sym.sname,
                                    fn_ty,
                                    sym.skind = Name_res.Unsafe_fn )
                            | _ -> None)
                        | _ -> None
                      in
                      match Name_res.lookup_module env id.name with
                      | Some sym -> (
                          match matches ~require_self:false sym with
                          | Some _ as hit -> hit
                          | None ->
                              List.find_map
                                (fun (sym : Name_res.symbol) ->
                                  if
                                    String.ends_with ~suffix:("$" ^ id.name)
                                      sym.sname
                                  then matches ~require_self:true sym
                                  else None)
                                (Name_res.module_symbols env))
                      | None ->
                          List.find_map
                            (fun (sym : Name_res.symbol) ->
                              if
                                String.ends_with ~suffix:("$" ^ id.name)
                                  sym.sname
                              then matches ~require_self:true sym
                              else None)
                            (Name_res.module_symbols env)
                    in
                    match local_candidate with
                    | Some (fname, fn_ty, is_unsafe) ->
                        if is_unsafe && ctx.unsafe_depth = 0 then
                          error ctx "E0400" span
                            ("call to unsafe method `" ^ id.name
                           ^ "` requires an unsafe block");
                        check_receiver fn_ty;
                        Typeck_backdrop.check_container_name ctx span fname
                          fn_ty;
                        let hargs =
                          check_args_against ctx env span fn_ty args ~check_expr
                            ~skip_first:true
                        in
                        Some
                          (Typeck_call_fmt.mk fn_ty.Hir.ret
                             (Hir.Expr_call
                                ( Hir.Call_method,
                                  Typeck_call_fmt.mk (Hir.Ty_fn fn_ty)
                                    (Hir.Expr_field (hrecv, fname))
                                    callee.espan,
                                  {
                                    Hir.aname = None;
                                    aspread = false;
                                    aexpr = hrecv;
                                    aspan = recv.espan;
                                  }
                                  :: hargs ))
                             span)
                    | None -> (
                        (* Cross-module method: a pub free function in an
                       imported module whose first parameter is [self]
                       of the receiver type. Identity is the defining
                       module, carried in the field name for MIR. *)
                        let name_matches (m : Hir.member) =
                          m.mem_name = id.name
                          || String.ends_with ~suffix:("$" ^ id.name) m.mem_name
                        in
                        let candidates =
                          List.concat_map
                            (fun (module_id, members) ->
                              (* The field name carries the defining
                                 module identity for MIR; use the
                                 canonical identity, not the import
                                 literal key. *)
                              let module_id =
                                Option.value
                                  (List.assoc_opt module_id ctx.module_ids)
                                  ~default:module_id
                              in
                              List.filter_map
                                (fun (m : Hir.member) ->
                                  match (m.mem_kind, m.mem_ty, m.mem_vis) with
                                  | Hir.Member_fn, Hir.Ty_fn fn_ty, Hir.Pub
                                    when name_matches m -> (
                                      match fn_ty.Hir.params with
                                      | (Some "self", self_ty, _) :: _
                                        when self_matches module_id self_ty ->
                                          Some
                                            ( module_id,
                                              m.mem_name,
                                              fn_ty,
                                              m.mem_unsafe )
                                      | _ -> None)
                                  | _ -> None)
                                members)
                            ctx.user_modules
                        in
                        match candidates with
                        | (module_id, mem_name, fn_ty, is_unsafe) :: _ ->
                            if is_unsafe && ctx.unsafe_depth = 0 then
                              error ctx "E0400" span
                                ("call to unsafe method `" ^ id.name
                               ^ "` requires an unsafe block");
                            check_receiver fn_ty;
                            let ctx =
                              if
                                List.mem mem_name
                                  Typeck_race.sync_callback_bases
                              then { ctx with callback_place = true }
                              else ctx
                            in
                            Typeck_backdrop.check_container_call ctx span
                              mem_name fn_ty;
                            let hargs =
                              check_args_against ctx env span fn_ty args
                                ~check_expr ~skip_first:true
                            in
                            if String.contains module_id 's' then
                              Typeck_race.check_sync ctx env span mem_name fn_ty
                                (hrecv
                                :: List.map (fun (a : Hir.arg) -> a.aexpr) hargs
                                );
                            Some
                              (Typeck_call_fmt.mk fn_ty.Hir.ret
                                 (Hir.Expr_call
                                    ( Hir.Call_method,
                                      Typeck_call_fmt.mk (Hir.Ty_fn fn_ty)
                                        (Hir.Expr_field
                                           (hrecv, module_id ^ "\x00" ^ mem_name))
                                        callee.espan,
                                      {
                                        Hir.aname = None;
                                        aspread = false;
                                        aexpr = hrecv;
                                        aspan = recv.espan;
                                      }
                                      :: hargs ))
                                 span)
                        | [] -> None))))
        | _ -> None
      in
      match method_attempt with
      | Some result -> result
      | None -> (
          let hcallee =
            check_expr
              { ctx with direct_builtin_call = true }
              env ~expected:None callee
          in
          let callee_kind =
            match callee.edesc with
            | Ast.Expr_name [ id ] -> (
                match Name_res.lookup env id.name with
                | Some sym when sym.skind = Name_res.Unsafe_fn ->
                    if ctx.unsafe_depth = 0 then
                      error ctx "E0400" span
                        ("call to unsafe function `" ^ id.name
                       ^ "` requires an unsafe block");
                    Hir.Call_normal
                | Some sym when sym.skind = Name_res.Extern_fn ->
                    if ctx.unsafe_depth = 0 then
                      error ctx "E0400" span
                        ("call to extern function `" ^ id.name
                       ^ "` requires an unsafe block");
                    Hir.Call_extern
                | _ -> Hir.Call_normal)
            | _ -> Hir.Call_normal
          in
          (* Generic and specialization method calls arrive as direct
             calls to the backing symbol with the receiver first. *)
          (match (hcallee.ety, callee.edesc, args) with
          | Hir.Ty_fn fn_ty, Ast.Expr_name [ callee_id ], first_arg :: _
            when String.contains callee_id.name '$'
                 &&
                 match String.split_on_char '$' callee_id.name with
                 | owner :: _ ->
                     String.length owner > 0
                     && owner.[0] >= 'A'
                     && owner.[0] <= 'Z'
                     || List.mem owner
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
                          ]
                 | [] -> false -> (
              match fn_ty.Hir.params with
              | (Some "self", Hir.Ty_pointer _, _) :: _ -> (
                  let recv =
                    match first_arg.arg_expr.edesc with
                    | Ast.Expr_unary (Ast.Addr, inner) -> inner
                    | _ -> first_arg.arg_expr
                  in
                  let method_name =
                    match
                      List.rev (String.split_on_char '$' callee_id.name)
                    with
                    | last :: _ -> last
                    | [] -> callee_id.name
                  in
                  (* Mangled instantiation names end in type arguments;
                     the method segment follows the owner segment. *)
                  let method_name =
                    match String.split_on_char '$' callee_id.name with
                    | _owner :: method_name :: _ -> method_name
                    | _ -> method_name
                  in
                  let recv_ty =
                    (check_expr
                       { ctx with diags = ref [] }
                       env ~expected:None recv
                      : Hir.expr)
                      .ety
                  in
                  match recv_ty with
                  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ -> ()
                  | _ ->
                      check_pointer_receiver ctx env span method_name recv
                        ~check_expr)
              | _ -> ())
          | _ -> ());
          (* Comptime parameter arguments must be compile-time evaluable,
         however the callee was reached: direct, aliased, imported, or
         method. The callee type carries the comptime flags. *)
          (match hcallee.ety with
          | Hir.Ty_fn fn_ty ->
              List.iteri
                (fun i (a : Ast.arg) ->
                  let param =
                    match a.arg_name with
                    | Some nid ->
                        List.find_opt
                          (fun (n, _, _) -> n = Some nid.name)
                          fn_ty.Hir.params
                    | None -> List.nth_opt fn_ty.Hir.params i
                  in
                  match param with
                  | Some (Some n, _, _)
                    when List.mem n fn_ty.Hir.comptime_params -> (
                      match
                        ( a.arg_expr.Ast.edesc,
                          Typeck_stmt_const.eval_const_init ctx a.arg_expr )
                      with
                      | Ast.Expr_name [ id ], _
                        when List.mem id.name ctx.current_comptime_params ->
                          ()
                      | _, Ok _ -> ()
                      | _, Error reason ->
                          error ctx "E0318" a.arg_span
                            (match reason with
                            | Some msg ->
                                "argument for comptime parameter `" ^ n
                                ^ "` cannot be computed at compile time: " ^ msg
                            | None ->
                                "argument for comptime parameter `" ^ n
                                ^ "` must be compile-time evaluable"))
                  | _ -> ())
                args
          | _ -> ());
          match hcallee.ety with
          | Hir.Ty_fn fn_ty ->
              (* thread.spawn / thread.scope return-type refinement *)
              let is_thread member =
                let head_is_thread head =
                  head = "\x00thread"
                  || String.starts_with ~prefix:"\x00thread/" head
                  ||
                  match Name_res.lookup env head with
                  | Some sym -> sym.sty = Hir.Ty_module "thread"
                  | None ->
                      List.assoc_opt head ctx.import_aliases = Some "thread"
                in
                match callee.edesc with
                | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, m) ->
                    head_is_thread id.name && m.name = member
                | Ast.Expr_name [ a; b ] ->
                    head_is_thread a.name && b.name = member
                | Ast.Expr_name [ a ] when member = "parallel_chunks" -> (
                    (* Generic expansion rewrites [thread.parallel_chunks]
                   to its mangled instantiation name
                   [parallel_chunks$<module-hash>$...] before this
                   check, so recognize that form too. The hash
                   segment distinguishes it from a user generic of
                   the same name in the caller's module. *)
                    match String.split_on_char '$' a.name with
                    | "parallel_chunks" :: hash :: _ :: _ ->
                        String.length hash = 8
                        && String.for_all
                             (fun c ->
                               (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
                             hash
                    | _ -> false)
                | _ -> false
              in
              if
                (is_thread "spawn" || is_thread "scope"
                || is_thread "parallel_chunks")
                && not
                     ((ctx.target.Va_base.Target.arch = Va_base.Target.X86_64
                      || ctx.target.Va_base.Target.arch = Va_base.Target.Aarch64
                      )
                     && ctx.target.Va_base.Target.os = Va_base.Target.Linux)
              then
                error ctx "E0300" span
                  "threads are only supported on Linux x86_64 and aarch64 for \
                   now. This target has no thread runtime yet, so \
                   thread.spawn, thread.scope, and thread.parallel_chunks \
                   cannot run here";
              if is_thread "spawn" then (
                let hargs =
                  Typeck_call_args.check_spawn_args ctx env span args
                    ~check_expr
                in
                Typeck_race.check_spawn ctx env span
                  (List.map (fun (a : Hir.arg) -> a.aexpr) hargs);
                let inner =
                  match hargs with
                  | { Hir.aexpr = { Hir.ety = Hir.Ty_fn f; _ }; _ } :: _ ->
                      f.Hir.ret
                  | _ -> Hir.Ty_void
                in
                let callee_ty =
                  Hir.Ty_fn
                    {
                      Hir.params =
                        List.mapi
                          (fun i (a : Hir.arg) ->
                            ( Some (if i = 0 then "f" else "args"),
                              a.Hir.aexpr.ety,
                              false ))
                          hargs;
                      ret = Hir.Ty_join_handle inner;
                      variadic = false;
                      comptime_params = [];
                    }
                in
                Typeck_call_fmt.mk (Hir.Ty_join_handle inner)
                  (Hir.Expr_call
                     ( Hir.Call_normal,
                       { hcallee with Hir.ety = callee_ty },
                       hargs ))
                  span)
              else if is_thread "scope" then
                let ctx =
                  { ctx with thread_scope_depth = ctx.thread_scope_depth + 1 }
                in
                let hargs =
                  List.map
                    (fun (a : Ast.arg) ->
                      {
                        Hir.aname = None;
                        aspread = a.arg_spread;
                        aexpr = check_expr ctx env ~expected:None a.arg_expr;
                        aspan = a.arg_span;
                      })
                    args
                in
                let ret =
                  match hargs with
                  | { Hir.aexpr = { Hir.ety = Hir.Ty_fn f; _ }; _ } :: _ ->
                      f.Hir.ret
                  | { Hir.aexpr; _ } :: _ -> aexpr.Hir.ety
                  | [] -> Hir.Ty_void
                in
                let callee_ty =
                  Hir.Ty_fn
                    {
                      Hir.params =
                        List.map
                          (fun (a : Hir.arg) ->
                            (Some "f", a.Hir.aexpr.ety, false))
                          hargs;
                      ret;
                      variadic = false;
                      comptime_params = [];
                    }
                in
                Typeck_call_fmt.mk ret
                  (Hir.Expr_call
                     ( Hir.Call_normal,
                       { hcallee with Hir.ety = callee_ty },
                       hargs ))
                  span
              else
                let sync_base = Typeck_race.sync_base_of_callee ctx callee in
                let ctx =
                  match sync_base with
                  | Some base when List.mem base Typeck_race.sync_callback_bases
                    ->
                      { ctx with callback_place = true }
                  | _ -> ctx
                in
                let ctx =
                  match (callee.edesc, fn_ty.Hir.params, args) with
                  | ( Ast.Expr_name [ callee_id ],
                      (Some "self", Hir.Ty_pointer _, _) :: _,
                      first_arg :: _ )
                    when String.contains callee_id.name '$' ->
                      {
                        ctx with
                        receiver_addr_span = Some first_arg.arg_expr.espan;
                      }
                  | ( Ast.Expr_name callee_path,
                      (Some "self", self_ty, _) :: _,
                      first_arg :: _ )
                    when (match self_ty with
                           | Hir.Ty_pointer _ -> false
                           | _ -> true)
                         && (match List.rev callee_path with
                           | last :: _ -> String.contains last.Ast.name '$'
                           | [] -> false)
                         &&
                         match first_arg.arg_expr.Ast.edesc with
                         | Ast.Expr_unary (Ast.Deref, _) -> true
                         | _ -> false ->
                      (* The generic method rewrite inserted this
                         dereference as the receiver adjustment for a
                         value self on a [*T] receiver; it is a
                         borrow, not a user raw dereference. *)
                      {
                        ctx with
                        receiver_deref_span = Some first_arg.arg_expr.espan;
                      }
                  | _ -> ctx
                in
                let hargs =
                  check_args_against ctx env span fn_ty args ~check_expr
                    ~skip_first:false
                in
                (* A bare [...] variadic exists only on extern
               declarations, so arguments past the fixed parameters
               cross the C boundary with no declared type to check
               at the declaration. Reject vectors there directly. *)
                if fn_ty.Hir.variadic then
                  List.iteri
                    (fun i (a : Hir.arg) ->
                      if i >= List.length fn_ty.Hir.params then
                        match
                          Typeck_attrs.vec_in_type ctx [] a.Hir.aexpr.Hir.ety
                        with
                        | Some vec_ty ->
                            error ctx "E0300" a.Hir.aspan
                              (Typeck_attrs.vec_c_boundary_message vec_ty)
                        | None -> ())
                    hargs;
                (match sync_base with
                | Some base ->
                    Typeck_race.check_sync ctx env span base fn_ty
                      (List.map (fun (a : Hir.arg) -> a.aexpr) hargs)
                | None -> ());
                Typeck_backdrop.check_container_callee ctx span callee fn_ty;
                if is_thread "parallel_chunks" then
                  Typeck_race.check_parallel ctx env span fn_ty
                    (List.map (fun (a : Hir.arg) -> a.aexpr) hargs);
                Typeck_call_fmt.mk fn_ty.Hir.ret
                  (Hir.Expr_call (callee_kind, hcallee, hargs))
                  span
          | Hir.Ty_invalid ->
              let hargs =
                List.map
                  (fun (a : Ast.arg) ->
                    {
                      Hir.aname = None;
                      aspread = a.arg_spread;
                      aexpr = check_expr ctx env ~expected:None a.arg_expr;
                      aspan = a.arg_span;
                    })
                  args
              in
              Typeck_call_fmt.mk Hir.Ty_invalid
                (Hir.Expr_call (callee_kind, hcallee, hargs))
                span
          | t ->
              error ctx "E0301" callee.espan
                ("value of type " ^ Hir_pp.ty_to_string t ^ " is not callable");
              Typeck_call_fmt.mk Hir.Ty_invalid Hir.Expr_invalid span))
