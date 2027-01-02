open Typeck_generic_state
module Ast = Va_syntax.Ast

let rec ty_of_type_arg ops st depth subst (e : Ast.expr) : Ast.ty option =
  match e.edesc with
  | Ast.Expr_type ty -> Some (ops.ty st depth subst ty)
  | Ast.Expr_unary (Ast.Deref, inner) ->
      (* A pointer type as a type argument: f of pointer type. *)
      Option.map
        (fun ty -> { Ast.tdesc = Ast.Ty_pointer ty; tspan = e.espan })
        (ty_of_type_arg ops st depth subst inner)
  | Ast.Expr_name path ->
      Some
        (ops.ty st depth subst
           { Ast.tdesc = Ast.Ty_name path; tspan = e.espan })
  | Ast.Expr_field (recv, field) -> (
      let rec path_of (e : Ast.expr) : Ast.ident list option =
        match e.edesc with
        | Ast.Expr_name path -> Some path
        | Ast.Expr_field (r, f) -> Option.map (fun p -> p @ [ f ]) (path_of r)
        | _ -> None
      in
      match path_of recv with
      | Some path ->
          Some { Ast.tdesc = Ast.Ty_name (path @ [ field ]); tspan = e.espan }
      | None -> None)
  | Ast.Expr_call (callee, args) -> (
      (* A type function call used as a type argument: f(List(i32)).
         Applied builtin types too: Box(thread.JoinHandle(i32)). *)
      let path_of_callee =
        match callee.edesc with
        | Ast.Expr_name path -> Some path
        | Ast.Expr_field (recv, field) ->
            let rec path_of (e : Ast.expr) : Ast.ident list option =
              match e.edesc with
              | Ast.Expr_name path -> Some path
              | Ast.Expr_field (r, f) ->
                  Option.map (fun p -> p @ [ f ]) (path_of r)
              | _ -> None
            in
            Option.map (fun p -> p @ [ field ]) (path_of recv)
        | _ -> None
      in
      match path_of_callee with
      | Some [ vec_id ] when vec_id.name = "vec" -> (
          (* A vector type as a type argument: f of vector type. *)
          match args with
          | [ lane; count ] -> (
              match
                ( ty_of_type_arg ops st depth subst lane.arg_expr,
                  count.arg_expr.edesc )
              with
              | Some lane_ty, Ast.Expr_literal lit ->
                  Some
                    {
                      Ast.tdesc =
                        Ast.Ty_applied
                          ( [ vec_id ],
                            [
                              lane_ty;
                              {
                                Ast.tdesc = Ast.Ty_literal lit;
                                tspan = count.arg_span;
                              };
                            ] );
                      tspan = e.espan;
                    }
              | _ -> None)
          | _ -> None)
      | Some path -> (
          match template_of_path st (List.map (fun i -> i.Ast.name) path) with
          | Some t when t.tret_type -> (
              match type_args_of_call ops st depth subst t args e.espan with
              | Some targs ->
                  Some (instantiate_type ops st depth t targs e.espan)
              | None -> None)
          | _ ->
              let targs =
                List.map
                  (fun (a : Ast.arg) ->
                    ty_of_type_arg ops st depth subst a.arg_expr)
                  args
              in
              if List.exists Option.is_none targs then None
              else
                Some
                  {
                    Ast.tdesc =
                      Ast.Ty_applied
                        ( List.map
                            (fun n -> ident n e.espan)
                            (qualify_path st
                               (List.map (fun i -> i.Ast.name) path)),
                          List.filter_map Fun.id targs );
                    tspan = e.espan;
                  })
      | None -> None)
  | _ -> None

and type_args_of_call ops st depth subst (t : template) (args : Ast.arg list)
    span : Ast.ty list option =
  let ok = ref true in
  let targs =
    List.map
      (fun (pname, idx) ->
        let arg =
          match
            List.find_opt
              (fun (a : Ast.arg) ->
                match a.arg_name with
                | Some id -> id.name = pname
                | None -> false)
              args
          with
          | Some a -> Some a
          | None -> List.nth_opt args idx
        in
        match arg with
        | None ->
            ok := false;
            error st span
              ("`" ^ t.tname ^ "` needs a type argument for `" ^ pname
             ^ "`: write for example `" ^ t.tname ^ "(i32, ...)`");
            ty_name "i32" span
        | Some a -> (
            match ty_of_type_arg ops st depth subst a.arg_expr with
            | Some ty -> ty
            | None ->
                ok := false;
                error st a.arg_span
                  ("the argument for type parameter `" ^ pname ^ "` of `"
                 ^ t.tname
                 ^ "` must be a type known at compile time, for example `"
                 ^ t.tname ^ "(i32, ...)`");
                ty_name "i32" span))
      t.ttype_params
  in
  if !ok then Some targs else None

and value_args_of_call (t : template) (args : Ast.arg list) : Ast.arg list =
  let type_indices = List.map snd t.ttype_params in
  let type_names = List.map fst t.ttype_params in
  List.filteri
    (fun i (a : Ast.arg) ->
      match a.arg_name with
      | Some id -> not (List.mem id.name type_names)
      | None -> not (List.mem i type_indices))
    args

and instantiate_fn ops st depth (t : template) (targs : Ast.ty list) span :
    string =
  Typeck_container_gate.check_operation st t targs span;
  let key =
    "fn:" ^ t.tkey ^ ":" ^ String.concat "$" (List.map encode_ty targs)
  in
  match List.assoc_opt key st.cache with
  | Some name -> name
  | None ->
      (* The defining module is an implementation module of the mem
         package ([mem/src/allocator.va]), not the entry identity. *)
      if Typeck_container_gate.template_in_package "mem" t then
        st.diags <- st.mem_gate st.structs t.tname targs span @ st.diags;
      let name = mangled_template t targs in
      st.cache <- (key, name) :: st.cache;
      st.instantiations <-
        (name, display_template st t targs, span) :: st.instantiations;
      if depth > max_depth then
        error st span
          ("type function instantiation is nested too deeply at `"
          ^ display_template st t targs
          ^ "`. This usually means a generic function calls itself with a \
             bigger type each time")
      else if check_cap st span (display_template st t targs) then (
        st.count <- st.count + 1;
        let subst =
          List.map2 (fun (pname, _) arg -> (pname, arg)) t.ttype_params targs
        in
        let params =
          List.filter
            (fun (p : Ast.param) ->
              match (p.pdesc, p.pty) with
              | Ast.Param_name _, Some ty when is_type_ty ty -> false
              | _ -> true)
            t.tsig.params
        in
        let saved_env = st.env in
        st.env <- Some t;
        st.span_stack <- span :: st.span_stack;
        let sig_ = ops.sig_ st (depth + 1) subst { t.tsig with Ast.params } in
        let locals =
          List.filter_map
            (fun (p : Ast.param) ->
              match (p.pdesc, p.pty) with
              | Ast.Param_name id, Some ty -> Some (id.name, ty)
              | _ -> None)
            sig_.params
        in
        let body = ops.block st (depth + 1) subst locals t.tbody in
        st.span_stack <- List.tl st.span_stack;
        st.env <- saved_env;
        let item : Ast.item =
          {
            t.titem with
            Ast.idesc =
              Ast.Item_fn
                {
                  fname = ident name t.titem.ispan;
                  fowner = None;
                  fowner_binders = [];
                  fowner_value_binders = [];
                  fvis = Ast.Private;
                  fsig = sig_;
                  fextern = None;
                  funsafe = false;
                  fbody = Some body;
                };
          }
        in
        st.generated <- item :: st.generated;
        st.fn_decls <- (name, sig_, body) :: st.fn_decls);
      name

(* Sync payload classification at type formation. *)
and check_sync_type_arg st (t : template) targs span =
  if Typeck_container_gate.template_is "sync" t.tname t then
    let kind =
      match t.tname with
      | "Mutex" | "RwLock" | "OnceValue" -> Some `Crossable
      | "Frozen" | "View" -> Some `Deep
      | "Channel" | "UnboundedChannel" | "Sender" | "Receiver" ->
          Some `Transferable
      | _ -> None
    in
    match (kind, targs) with
    | Some kind, arg :: _ -> (
        let rec bad (ty : Ast.ty) : string option =
          match ty.tdesc with
          | Ast.Ty_slice _ -> (
              match kind with
              | `Deep -> None
              | _ -> Some "a slice aliases storage outside the primitive")
          | Ast.Ty_pointer _ | Ast.Ty_many_pointer _ | Ast.Ty_sentinel_pointer _
            ->
              Some "a raw pointer is not allowed here"
          | Ast.Ty_fn _ -> Some "a function value is not allowed here"
          | Ast.Ty_name path -> (
              let names = List.map (fun i -> i.Ast.name) path in
              let last = match List.rev names with x :: _ -> x | [] -> "" in
              if
                last = "Backdrop"
                && List.exists
                     (fun seg ->
                       seg = "backdrop"
                       || String.starts_with ~prefix:".backdrop." seg)
                     names
              then
                Some
                  "a `backdrop.Backdrop` view is frame-bound and cannot be \
                   stored in a channel or synchronization payload; send a \
                   `backdrop.OwnedBackdrop` and derive the view with \
                   `owned.backdrop()` where it is used"
              else if last = "str" && kind <> `Deep then
                Some "a `str` view may point into mutable storage"
              else if
                Typeck_container_gate.container_kind st names = Some `Fixed
              then
                Some
                  "a fixed-storage container aliases a caller buffer, so it \
                   cannot be stored here; use the owning container, whose \
                   teardown finishes its elements exactly once"
              else if
                Typeck_container_gate.container_kind st names = Some `Owning
                && (kind = `Deep || t.tname = "OnceValue")
              then
                Some
                  "an owning container cannot be copied out of this primitive, \
                   because the copy would alias the same storage and duplicate \
                   the obligation to finish it"
              else if
                Typeck_container_gate.container_kind st names = Some `Owning
              then None
              else if
                List.mem last
                  [
                    "Mutex";
                    "RwLock";
                    "Frozen";
                    "Sender";
                    "Receiver";
                    "Once";
                    "OnceValue";
                    "Semaphore";
                    "WaitGroup";
                    "Condvar";
                    "Allocator";
                    "Reader";
                    "Writer";
                  ]
                && kind <> `Transferable
              then
                Some ("a `" ^ last ^ "` cannot be stored inside this primitive")
              else if Typeck_container_gate.is_annotated_path st names then
                (* An annotated handle owns its fields through its
                   finisher: the payload moves once and teardown
                   finishes it exactly once, so its internal storage
                   is not walked here. The container gate has already
                   rejected retained and unannotated aggregate forms. *)
                None
              else
                match List.assoc_opt last st.structs with
                | Some fields ->
                    List.find_map
                      (fun (f : Ast.field) ->
                        Option.map
                          (fun why -> "field `" ^ f.fname.name ^ "`: " ^ why)
                          (bad f.fty))
                      fields
                | None -> (
                    match List.assoc_opt last st.aliases with
                    | Some target -> bad target
                    | None -> None))
          | Ast.Ty_applied (path, args) ->
              let names = List.map (fun i -> i.Ast.name) path in
              let last = match List.rev names with x :: _ -> x | [] -> "" in
              if Typeck_container_gate.container_kind st names = Some `Fixed
              then
                Some
                  "a fixed-storage container aliases a caller buffer, so it \
                   cannot be stored here; use the owning container, whose \
                   teardown finishes its elements exactly once"
              else if
                Typeck_container_gate.container_kind st names = Some `Owning
                && (kind = `Deep || t.tname = "OnceValue")
              then
                Some
                  "an owning container cannot be copied out of this primitive, \
                   because the copy would alias the same storage and duplicate \
                   the obligation to finish it"
              else if
                Typeck_container_gate.container_kind st names = Some `Owning
              then
                (* The container itself transfers once; its element
                   types still classify, so a slice or pointer element
                   that aliases outside storage stays rejected. A
                   must-consume key is rejected by the container gate. *)
                List.find_map bad args
              else if
                List.mem last
                  [
                    "Mutex";
                    "RwLock";
                    "Frozen";
                    "Sender";
                    "Receiver";
                    "OnceValue";
                  ]
                && kind <> `Transferable
              then
                Some ("a `" ^ last ^ "` cannot be stored inside this primitive")
              else List.find_map bad args
          | Ast.Ty_optional inner -> bad inner
          | Ast.Ty_tuple members | Ast.Ty_union members ->
              List.find_map bad members
          | Ast.Ty_record fields ->
              List.find_map
                (fun (f : Ast.field) ->
                  Option.map
                    (fun why -> "field `" ^ f.fname.name ^ "`: " ^ why)
                    (bad f.fty))
                fields
          | Ast.Ty_array (_, inner) -> bad inner
          | _ -> None
        in
        match bad arg with
        | Some why ->
            let diag =
              Va_base.Diagnostic.error ~code:"E0515" ~span
                ("`" ^ t.tname ^ "(...)` cannot hold this type, because " ^ why
               ^ ". Copy plain data in instead")
            in
            if
              not
                (List.exists
                   (fun (d : Va_base.Diagnostic.t) ->
                     d.code = diag.code && d.message = diag.message)
                   st.diags)
            then st.diags <- diag :: st.diags
        | None -> ())
    | _ -> ()

(* [sync.View(T)]: read-only twin, layout-identical to [T]. *)
and view_ty st span seen (ty : Ast.ty) : Ast.ty =
  let mk desc = { Ast.tdesc = desc; tspan = ty.tspan } in
  match ty.tdesc with
  | Ast.Ty_slice (_, elem) ->
      mk (Ast.Ty_slice (true, view_ty st span seen elem))
  | Ast.Ty_optional inner -> mk (Ast.Ty_optional (view_ty st span seen inner))
  | Ast.Ty_tuple members ->
      mk (Ast.Ty_tuple (List.map (view_ty st span seen) members))
  | Ast.Ty_union members ->
      mk (Ast.Ty_union (List.map (view_ty st span seen) members))
  | Ast.Ty_array (len, inner) ->
      mk (Ast.Ty_array (len, view_ty st span seen inner))
  | Ast.Ty_record fields ->
      mk
        (Ast.Ty_record
           (List.map
              (fun (f : Ast.field) ->
                { f with Ast.fvis = Ast.Pub; fty = view_ty st span seen f.fty })
              fields))
  | Ast.Ty_name path -> (
      let names = List.map (fun i -> i.Ast.name) path in
      let last = match List.rev names with x :: _ -> x | [] -> "" in
      match List.assoc_opt last seen with
      | Some view_name -> ty_name view_name span
      | None -> (
          match List.assoc_opt last st.structs with
          | Some fields ->
              let view_name =
                "View$"
                ^ String.sub (Digest.to_hex (Digest.string "sync")) 0 8
                ^ "$" ^ encode_ty ty
              in
              if List.mem_assoc view_name st.structs then ty_name view_name span
              else (
                st.structs <- (view_name, []) :: st.structs;
                let seen = (last, view_name) :: seen in
                let fields =
                  List.map
                    (fun (f : Ast.field) ->
                      {
                        f with
                        Ast.fvis = Ast.Pub;
                        fty = view_ty st span seen f.fty;
                      })
                    fields
                in
                st.structs <-
                  (view_name, fields)
                  :: List.filter (fun (n, _) -> n <> view_name) st.structs;
                st.generated <-
                  {
                    Ast.idesc =
                      Ast.Item_struct
                        {
                          sname = ident view_name span;
                          svis = Ast.Private;
                          sfields = fields;
                        };
                    ispan = span;
                    iattrs = [];
                    idocs = [];
                  }
                  :: st.generated;
                ty_name view_name span)
          | None -> ty))
  | Ast.Ty_applied (path, args) -> (
      (* Applied struct instantiations (for example a generic struct
         type) resolve through the generated struct registry by their
         mangled name when present. *)
      let names = List.map (fun i -> i.Ast.name) path in
      let last = match List.rev names with x :: _ -> x | [] -> "" in
      let mangled = last ^ "$" ^ String.concat "$" (List.map encode_ty args) in
      let found =
        List.find_opt
          (fun (n, _) ->
            n = mangled
            || String.starts_with ~prefix:(last ^ "$") n
               && String.ends_with
                    ~suffix:("$" ^ String.concat "$" (List.map encode_ty args))
                    n)
          st.structs
      in
      match found with
      | Some (name, _) -> view_ty st span seen (ty_name name span)
      | None -> ty)
  | _ -> ty

and instantiate_type ops st depth (t : template) (targs : Ast.ty list) span :
    Ast.ty =
  Typeck_container_gate.check_formation st t targs span;
  check_sync_type_arg st t targs span;
  if Typeck_container_gate.template_is "sync" "View" t then
    match targs with
    | [ arg ] -> view_ty st span [] arg
    | _ -> ty_name "i32" span
  else
    let key =
      "ty:" ^ t.tkey ^ ":" ^ String.concat "$" (List.map encode_ty targs)
    in
    match List.assoc_opt key st.cache with
    | Some name -> ty_name name span
    | None ->
        if depth > max_depth then (
          error st span
            ("type function instantiation is nested too deeply at `"
            ^ display_template st t targs
            ^ "`. This usually means a type function keeps creating bigger \
               types, for example by containing itself with a bigger type \
               argument each time");
          ty_name "i32" span)
        else if not (check_cap st span (display_template st t targs)) then
          ty_name "i32" span
        else (
          st.count <- st.count + 1;
          let subst =
            List.map2 (fun (pname, _) arg -> (pname, arg)) t.ttype_params targs
          in
          st.span_stack <- span :: st.span_stack;
          let evaluated = eval_type_body ops st depth t subst span in
          st.span_stack <- List.tl st.span_stack;
          match evaluated with
          | Some ty ->
              (* Cache only struct instantiations under their own name;
               other results are plain types and need no identity. *)
              (match ty.tdesc with
              | Ast.Ty_name [ id ] when String.contains id.name '$' ->
                  st.cache <- (key, id.name) :: st.cache
              | _ -> ());
              ty
          | None -> ty_name "i32" span)

and eval_type_body ops st depth (t : template) (subst : subst) span :
    Ast.ty option =
  let rec eval_block (env : (string * Ast.ty) list) (b : Ast.block) :
      Ast.ty option =
    let rec go env = function
      | [] -> None
      | (s : Ast.stmt) :: rest -> (
          match s.sdesc with
          | Ast.Stmt_return (Some e) -> eval_expr env e
          | Ast.Stmt_decl
              {
                Ast.idesc =
                  Ast.Item_binding
                    {
                      bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
                      binit = Some init;
                      _;
                    };
                _;
              } -> (
              match eval_expr env init with
              | Some ty -> go ((id.name, ty) :: env) rest
              | None -> go env rest)
          | Ast.Stmt_expr e -> (
              (* A conditional statement chooses the returned type:
                 [if T == i32 { return str }] followed by more code. *)
              match e.edesc with
              | Ast.Expr_if _ | Ast.Expr_switch _ | Ast.Expr_block _
              | Ast.Expr_comptime _ -> (
                  match eval_expr env e with
                  | Some _ as ty -> ty
                  | None -> go env rest)
              | _ -> if rest = [] then eval_expr env e else go env rest)
          | _ -> go env rest)
    in
    go env b.bstmts
  and eval_expr env (e : Ast.expr) : Ast.ty option =
    match e.edesc with
    | Ast.Expr_type ({ Ast.tdesc = Ast.Ty_record fields; _ } as _ty) ->
        (* Nominal struct identity is the instantiation. *)
        let name = mangled_template t (List.map snd subst) in
        if List.mem_assoc name st.structs then Some (ty_name name span)
        else (
          st.structs <- (name, fields) :: st.structs;
          st.struct_insts <-
            (name, (t.tkey, List.map snd subst)) :: st.struct_insts;
          st.instantiations <-
            (name, display_template st t (List.map snd subst), span)
            :: st.instantiations;
          let fields = List.map (ops.field st (depth + 1) subst) fields in
          st.structs <-
            (name, fields) :: List.filter (fun (n, _) -> n <> name) st.structs;
          let item : Ast.item =
            {
              Ast.idesc =
                Ast.Item_struct
                  {
                    sname = ident name span;
                    svis = Ast.Private;
                    sfields = fields;
                  };
              ispan = span;
              iattrs = [];
              idocs = [];
            }
          in
          st.generated <- item :: st.generated;
          Some (ty_name name span))
    | Ast.Expr_type ty -> Some (ops.ty st (depth + 1) subst ty)
    | Ast.Expr_name [ id ] -> (
        match List.assoc_opt id.name env with
        | Some ty -> Some ty
        | None -> (
            match List.assoc_opt id.name subst with
            | Some ty -> Some ty
            | None -> Some (ty_name id.name e.espan)))
    | Ast.Expr_call (callee, args) -> (
        let callee_path =
          let rec go (e : Ast.expr) =
            match e.edesc with
            | Ast.Expr_name path -> Some (List.map (fun i -> i.Ast.name) path)
            | Ast.Expr_field (recv, field) ->
                Option.map (fun p -> p @ [ field.name ]) (go recv)
            | _ -> None
          in
          go callee
        in
        match callee_path with
        | Some path -> (
            match template_of_path st path with
            | Some t2 when t2.tret_type -> (
                match type_args_of_call ops st depth subst t2 args e.espan with
                | Some targs ->
                    Some (instantiate_type ops st (depth + 1) t2 targs e.espan)
                | None -> None)
            | _ -> None)
        | _ -> None)
    | Ast.Expr_switch (scrut, arms) -> (
        (* [switch T { case i32 { return str } else { return bool } }]
           in a type function body chooses the returned type. *)
        let scrut = ops.expr st depth subst [] scrut in
        let scrut_ty =
          match scrut.edesc with
          | Ast.Expr_type ty -> Some ty
          | Ast.Expr_name [ id ] -> (
              match List.assoc_opt id.name env with
              | Some ty -> Some ty
              | None -> Some (ty_name id.name scrut.espan))
          | Ast.Expr_name path ->
              Some { Ast.tdesc = Ast.Ty_name path; tspan = scrut.espan }
          | _ -> None
        in
        match scrut_ty with
        | None -> None
        | Some scrut_ty ->
            let rec go = function
              | [] -> None
              | (arm : Ast.arm) :: rest ->
                  let matches =
                    match arm.arm_pat with
                    | None -> true
                    | Some { Ast.pat_desc = Ast.Pat_type ty; _ } ->
                        ast_type_eq st scrut_ty (ops.ty st (depth + 1) subst ty)
                        = Some true
                    | Some { Ast.pat_desc = Ast.Pat_wildcard; _ } -> true
                    | Some _ -> false
                  in
                  if matches then eval_block env arm.arm_body else go rest
            in
            go arms)
    | Ast.Expr_if ife -> (
        match
          Typeck_comptime.eval_result ~consts:st.consts ~fns:st.fn_decls
            ~layout:(layout_of ops st) ~offset:st.offset ~type_pred:st.type_pred
            ~type_eq:(ast_type_eq st)
            (ops.expr st depth subst [] ife.if_cond)
        with
        | Ok (Typeck_comptime.VBool true) -> eval_block env ife.if_then
        | Ok (Typeck_comptime.VBool false) -> (
            match ife.if_else with
            | Some (Ast.Else_block b) -> eval_block env b
            | Some (Ast.Else_if e2) -> eval_expr env e2
            | None -> None)
        | _ ->
            error st ife.if_cond.espan
              "the condition choosing a type must be known at compile time, \
               for example a comparison of `@size_of(T)` with a literal";
            None)
    | Ast.Expr_block b -> eval_block env b
    | Ast.Expr_comptime b -> eval_block env b
    | _ -> None
  in
  let saved_env = st.env in
  st.env <- Some t;
  let evaluated = eval_block [] t.tbody in
  st.env <- saved_env;
  match evaluated with
  | Some ty -> Some ty
  | None ->
      error st span
        ("the body of type function `" ^ t.tname
       ^ "` must return a type, for example `return struct { items: []T, len: \
          usize }`, `return []T`, or `return T`");
      None

and layout_of ops st (ty : Ast.ty) : (int * int) option =
  match st.layout ty with
  | Some _ as r -> r
  | None -> (
      match ty.tdesc with
      | Ast.Ty_name [ id ] -> (
          match List.assoc_opt id.name st.structs with
          | Some fields ->
              let rec go offset align = function
                | [] ->
                    let size =
                      if align = 0 then 0
                      else (offset + align - 1) / align * align
                    in
                    Some (size, max align 1)
                | (f : Ast.field) :: rest -> (
                    match layout_of ops st f.fty with
                    | Some (size, a) ->
                        let offset = (offset + a - 1) / a * a in
                        go (offset + size) (max align a) rest
                    | None -> None)
              in
              go 0 1 fields
          | None -> None)
      | Ast.Ty_slice _ -> Some (16, 8)
      | Ast.Ty_pointer _ | Ast.Ty_many_pointer _ -> Some (8, 8)
      | _ -> None)
