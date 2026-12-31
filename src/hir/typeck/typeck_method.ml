open Typeck_state
module Ast = Va_syntax.Ast
module D = Va_base.Diagnostic
module P = Typeck_method_pattern

(** Method definition validation and desugaring.

    The owner head declares the owner's type parameters:
    [List(T: type).push(self: *List(T), value: T)]. This pass checks every
    definition against the head rules, then desugars binders into leading
    [T: type] parameters so generic expansion, templates, and instantiation keep
    working on the form they already know. The binders stay on the item: the
    backing symbol, formatter, and editor read the definition as written. *)

open Typeck_method_owner
open Typeck_method_check

let type_param_names (sig_ : Ast.fn_sig) =
  List.filter_map
    (fun (p : Ast.param) ->
      match (p.pdesc, p.pty) with
      | Ast.Param_name id, Some ty when is_type_ty ty -> Some id.name
      | _ -> None)
    sig_.params

let param_name (p : Ast.param) =
  match p.pdesc with Ast.Param_name id -> Some id.name | _ -> None

let known_type_name ctx decls items name =
  List.mem name primitives
  || List.exists (fun (n, _, _) -> n = name) decls.structs
  || List.exists (fun (n, _, _, _) -> n = name) decls.enums
  || List.mem_assoc name decls.aliases
  || local_type_fn_arity items name <> None
  || is_type_binding items name
  || List.exists (fun lr -> lr.lr_name = name) ctx.local_reexports
  || List.exists
       (fun (key, _) ->
         key = name || String.ends_with ~suffix:("\x00" ^ name) key)
       ctx.imported_structs
  || List.exists
       (fun (key, _, _, _) ->
         key = name || String.ends_with ~suffix:("\x00" ^ name) key)
       ctx.imported_enums
  || List.exists
       (fun (key, _, _) ->
         key = name || String.ends_with ~suffix:("\x00" ^ name) key)
       ctx.imported_aliases

let process ctx decls (file : Ast.file) : Ast.file * D.t list =
  let diags = ref [] in
  let error ?fix ?secondary code span message =
    let d = D.error ~code ~span message in
    let d = match fix with Some f -> { d with D.fix = Some f } | None -> d in
    let d =
      match secondary with Some s -> { d with D.secondary = s } | None -> d
    in
    diags := d :: !diags
  in
  let items = file.fitems in
  let defs = ref [] in
  let desugar_item (item : Ast.item) : Ast.item =
    match item.idesc with
    | Ast.Item_fn f when f.fowner <> None ->
        let owner = Option.get f.fowner in
        let path = owner_path owner in
        let base = match List.rev path with x :: _ -> x | [] -> "" in
        let info = resolve_owner ctx decls items path in
        let binders = Ast.binder_names f.fowner_binders in
        let value_binders =
          List.map (fun (id, _) -> id.Ast.name) f.fowner_value_binders
        in
        let tparams = type_param_names f.fsig in
        let binder_spans =
          List.map (fun (id : Ast.ident) -> id.nspan) f.fowner_binders
        in
        let head_bare =
          List.filter
            (fun (id : Ast.ident) -> not (List.mem id.nspan binder_spans))
            (List.concat_map bare_names (head_args owner))
        in
        let display_head binders' =
          Ast.ty_display
            (List.map
               (fun n -> { Ast.name = n; nspan = f.fname.nspan })
               binders')
            owner
        in
        (* Old spelling first, before any resolution: a bare head name
           with a matching [name: type] parameter is the old form even
           when a type of that name exists. *)
        let old_names =
          List.filter
            (fun name ->
              List.mem name tparams
              && (not (List.mem name binders))
              && List.exists (fun id -> id.Ast.name = name) head_bare)
            tparams
        in
        List.iter
          (fun name ->
            let new_head = display_head (binders @ old_names) in
            error "E0324" f.fname.nspan
              (Printf.sprintf
                 "`%s` is declared in the owner now; write `%s.%s` and remove \
                  `%s: type` from the parameters (or run `va check --fix`)"
                 name new_head f.fname.name name))
          old_names;
        (* Binder discipline. *)
        let rec check_dup_binders seen = function
          | [] -> ()
          | (id : Ast.ident) :: rest ->
              if List.mem id.name seen then
                error "E0324" id.nspan
                  (Printf.sprintf
                     "`%s` is bound twice in the owner; give each parameter \
                      its own name"
                     id.name);
              check_dup_binders (id.name :: seen) rest
        in
        check_dup_binders [] f.fowner_binders;
        List.iter
          (fun (id : Ast.ident) ->
            if List.mem id.name binders then
              error "E0324" id.nspan
                (Printf.sprintf
                   "`%s` is already bound in this owner; a head cannot refer \
                    back to its own parameter, write `%s` with a second binder \
                    or a concrete second argument"
                   id.name (display_head binders)))
          head_bare;
        List.iter
          (fun (id, _) ->
            error "E0324" id.Ast.nspan
              (Printf.sprintf
                 "methods on `%s(%s)` need comptime value parameters, which \
                  are not supported yet"
                 base id.Ast.name))
          f.fowner_value_binders;
        (* Unknown bare head names and arity, nested included. *)
        let rec check_head_ty (ty : Ast.ty) =
          match ty.tdesc with
          | Ast.Ty_applied (path, args) ->
              let names = List.map (fun id -> id.Ast.name) path in
              let nested = resolve_owner ctx decls items names in
              (match nested.okind with
              | KType_fn arity when List.length args <> arity ->
                  error "E0324" ty.tspan
                    (Printf.sprintf
                       "`%s` takes %d type argument%s, but this owner gives \
                        %d%s"
                       (P.last_name path) arity
                       (if arity = 1 then "" else "s")
                       (List.length args)
                       (if List.length args < arity then
                          "; write the remaining arguments explicitly, for \
                           example a binder or a concrete type, for a partial \
                           specialization"
                        else ""))
              | KStruct | KEnum | KPrimitive | KAlias _ ->
                  error "E0324" ty.tspan
                    (Printf.sprintf
                       "`%s` takes 0 type arguments, but this owner gives %d"
                       (P.last_name path) (List.length args))
              | _ -> ());
              List.iter check_head_ty args
          | Ast.Ty_name [ id ]
            when (not (List.mem id.name binders))
                 && (not (List.mem id.name value_binders))
                 && not (List.mem id.name old_names) ->
              if not (known_type_name ctx decls items id.name) then
                error "E0324" id.nspan
                  (Printf.sprintf
                     "unknown type `%s`; to make it a type parameter, write \
                      `%s`"
                     id.name
                     (display_head (binders @ [ id.name ])))
          | Ast.Ty_pointer t | Ast.Ty_optional t | Ast.Ty_many_pointer t ->
              check_head_ty t
          | Ast.Ty_slice (_, t) -> check_head_ty t
          | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.iter check_head_ty ts
          | _ -> ()
        in
        check_head_ty owner;
        let unknown_names =
          List.filter
            (fun (id : Ast.ident) ->
              (not (List.mem id.name binders))
              && (not (List.mem id.name value_binders))
              && (not (List.mem id.name old_names))
              && not (known_type_name ctx decls items id.name))
            head_bare
          |> List.map (fun (id : Ast.ident) -> id)
        in
        (* Owner kind and orphan rule. *)
        let alias_head =
          match info.okind with KAlias _ -> true | _ -> false
        in
        (match info.okind with
        | KFunction ->
            error "E0324" f.fname.nspan
              (Printf.sprintf
                 "`%s` is a function, not a type; a method owner must be a type"
                 base)
        | KValue ->
            error "E0324" f.fname.nspan
              (Printf.sprintf
                 "`%s` is a value, not a type; a method owner must be a type"
                 base)
        | KUnknown ->
            if old_names = [] then
              error "E0320" f.fname.nspan
                (Printf.sprintf "unknown type `%s`" base)
        | KAlias target -> (
            match alias_kind target with
            | Some KUnion ->
                error "E0324" f.fname.nspan
                  (Printf.sprintf
                     "methods on the union `%s` are not supported yet; write a \
                      plain function taking the union as its first parameter"
                     base)
            | Some KRecord ->
                error "E0324" f.fname.nspan
                  (Printf.sprintf
                     "`%s` is a record type; records stay plain functions, so \
                      drop the owner and keep `self` as the first parameter"
                     base)
            | _ -> ())
        | KStruct | KEnum | KType_fn _ | KPrimitive | KUnion | KRecord -> ());
        (match info.opackage with
        | Some pkg when info.okind <> KPrimitive ->
            error "E0324" f.fname.nspan
              (Printf.sprintf
                 "`%s` is defined in package `%s`; methods on it can only be \
                  defined in that package"
                 base pkg)
        | _ -> ());
        (* Callable field collision. *)
        List.iter
          (fun (field, is_fn) ->
            if field = f.fname.name && is_fn then
              error "E0324" f.fname.nspan
                (Printf.sprintf
                   "`%s` already has a field `%s` holding a function; a method \
                    with the same name would never be called, rename one of \
                    them"
                   base field))
          info.ofields;
        (* Parameters: type parameters, then self, then the rest. *)
        let all_binders = binders @ old_names in
        List.iter
          (fun name ->
            if List.mem name binders then
              error "E0324" f.fname.nspan
                (Printf.sprintf
                   "`%s` is already bound by the owner `%s`; rename this \
                    method parameter, or remove `%s: type` if it is not a new \
                    one"
                   name (display_head binders) name))
          tparams;
        let rec dup_tparams seen = function
          | [] -> ()
          | name :: rest ->
              if List.mem name seen then
                error "E0324" f.fname.nspan
                  (Printf.sprintf
                     "`%s` is declared twice in this method's type parameters"
                     name);
              dup_tparams (name :: seen) rest
        in
        dup_tparams []
          (List.filter (fun n -> not (List.mem n all_binders)) tparams);
        List.iter
          (fun (p : Ast.param) ->
            if p.prest || p.pdesc = Ast.Param_variadic then
              error "E0324" p.pspan
                "variadic methods are not supported yet; take a slice \
                 parameter instead")
          f.fsig.params;
        let value_params =
          List.filter
            (fun (p : Ast.param) ->
              match p.pty with Some ty -> not (is_type_ty ty) | None -> true)
            f.fsig.params
        in
        let self_param =
          List.find_opt (fun p -> param_name p = Some "self") value_params
        in
        (match (self_param, f.fsig.ret) with
        | Some _, Some ret when is_type_ty ret ->
            error "E0324" f.fname.nspan
              (Printf.sprintf
                 "`%s` returns a type, so it cannot be a receiver method; make \
                  it an associated definition without `self`, or a plain type \
                  function"
                 f.fname.name)
        | _ -> ());
        (match value_params with
        | first :: _ when param_name first = Some "this" ->
            error "E0324" first.pspan
              (Printf.sprintf
                 "the receiver of a method is named `self`; rename `this` to \
                  `self`, or drop the `%s.` owner to make this a plain \
                  function"
                 base)
        | _ -> ());
        (match self_param with
        | Some self_p
          when match info.okind with
               | KFunction | KValue | KUnknown -> false
               | _ -> true -> (
            (match value_params with
            | first :: _ when first != self_p ->
                let first_name = Option.value (param_name first) ~default:"_" in
                let backdrop_like =
                  match first.pty with
                  | Some ty ->
                      let d = Ast.ty_display [] ty in
                      String.ends_with ~suffix:"Backdrop" d
                      || String.ends_with ~suffix:"Allocator" d
                  | None -> false
                in
                if backdrop_like then
                  error "E0324" self_p.pspan
                    (Printf.sprintf
                       "`self` must come before `%s`; backdrop and allocator \
                        parameters follow the receiver"
                       first_name)
                else
                  error "E0324" self_p.pspan
                    (Printf.sprintf
                       "`self` must be the first parameter after any type \
                        parameters; move it before `%s`"
                       first_name)
            | _ -> ());
            match self_p.pty with
            | Some self_ty -> (
                let owner_bare = Ast.ty_display [] owner in
                let check_self_inner inner =
                  if not (P.ty_equal inner owner) then
                    let inner_base =
                      match inner.tdesc with
                      | Ast.Ty_name p | Ast.Ty_applied (p, _) -> P.last_name p
                      | _ -> ""
                    in
                    if inner_base <> base && inner_base <> "" then
                      error "E0324" self_p.pspan
                        (Printf.sprintf
                           "method `%s.%s` has receiver `%s`, but the owner is \
                            `%s`; the receiver must be `%s` or `*%s`"
                           base f.fname.name
                           (Ast.ty_display [] self_ty)
                           owner_bare owner_bare owner_bare)
                    else
                      error "E0324" self_p.pspan
                        (Printf.sprintf
                           "the owner and the receiver `%s` disagree; the \
                            receiver must repeat the owner, write `self: %s` \
                            or `self: *%s`, or use `%s` as the owner"
                           (Ast.ty_display [] self_ty)
                           owner_bare owner_bare (Ast.ty_display [] inner))
                in
                match self_ty.tdesc with
                | Ast.Ty_pointer inner -> (
                    match inner.tdesc with
                    | Ast.Ty_pointer _ ->
                        error "E0324" self_p.pspan
                          (Printf.sprintf
                             "a receiver cannot be `%s`; the receiver must be \
                              `%s` or `*%s`"
                             (Ast.ty_display [] self_ty)
                             owner_bare owner_bare)
                    | _ -> check_self_inner inner)
                | Ast.Ty_optional _ ->
                    error "E0324" self_p.pspan
                      (Printf.sprintf
                         "a receiver cannot be `%s`; take `self: *%s` and \
                          handle the null case at the call site, or make this \
                          a plain function"
                         (Ast.ty_display [] self_ty)
                         owner_bare)
                | Ast.Ty_slice _ | Ast.Ty_many_pointer _ ->
                    error "E0324" self_p.pspan
                      (Printf.sprintf
                         "a receiver cannot be `%s`; the receiver must be `%s` \
                          or `*%s`"
                         (Ast.ty_display [] self_ty)
                         owner_bare owner_bare)
                | _ -> check_self_inner self_ty)
            | None -> ())
        | Some _ | None -> ());
        (* Record the definition for duplicate, overlap, and
           specialization checks. Alias heads resolve to the pattern
           they denote; identity governs lookup, not precedence. *)
        let pattern, group_base =
          match info.okind with
          | KAlias target -> (
              match alias_pattern ctx decls items [] target with
              | Some (oid, pat) -> (pat, oid)
              | None -> (owner, info.oid))
          | _ -> (owner, info.oid)
        in
        defs :=
          {
            dname = f.fname.name;
            dspan = f.fname.nspan;
            dpattern = pattern;
            dbinders = all_binders;
            dsig = strip_owner_params all_binders f.fsig;
            dvis = f.fvis;
            dunsafe = f.funsafe;
            dalias_head = alias_head;
            dhas_self = self_param <> None;
            dgroup = group_base ^ "\x00" ^ f.fname.name;
            ddisplay = display_head binders ^ "." ^ f.fname.name;
            dwhere = None;
          }
          :: !defs;
        (* Desugar: binders become leading type parameters. *)
        let binder_params =
          List.map
            (fun (id : Ast.ident) ->
              {
                Ast.pdesc = Ast.Param_name id;
                pty =
                  Some
                    {
                      Ast.tdesc = Ast.Ty_name [ { id with name = "type" } ];
                      tspan = id.nspan;
                    };
                pcomptime = false;
                prest = false;
                pspan = id.nspan;
              })
            (List.filter
               (fun (id : Ast.ident) -> not (List.mem id.name tparams))
               (f.fowner_binders @ unknown_names))
        in
        let sig_ = { f.fsig with Ast.params = binder_params @ f.fsig.params } in
        { item with Ast.idesc = Ast.Item_fn { f with fsig = sig_ } }
    | Ast.Item_fn f ->
        (* Plain functions: duplicate type parameters are still an
           error, and a record receiver stays plain-function sugar. *)
        let tparams = type_param_names f.fsig in
        let rec dup seen = function
          | [] -> ()
          | name :: rest ->
              if List.mem name seen then
                error "E0324" f.fname.nspan
                  (Printf.sprintf
                     "`%s` is declared twice in this function's type parameters"
                     name);
              dup (name :: seen) rest
        in
        dup [] tparams;
        item
    | _ -> item
  in
  let new_items = List.map desugar_item items in
  Typeck_method_check.check_pairs
    ~error:(fun code span message -> error code span message)
    (List.rev !defs)
    (Typeck_method_check.imported_defs ctx decls items);
  ({ file with Ast.fitems = new_items }, List.rev !diags)
