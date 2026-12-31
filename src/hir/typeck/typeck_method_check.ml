open Typeck_state
module Ast = Va_syntax.Ast
module P = Typeck_method_pattern
open Typeck_method_owner

(** Duplicate, overlap, alias-collision, and specialization checks across the
    method definitions of one owner, including definitions imported from other
    modules of the package. *)

(* ---- definition records ---- *)

type defn = {
  dname : string;
  dspan : Va_base.Span.t;
  dpattern : Ast.ty;
  dbinders : string list;
  dsig : Ast.fn_sig; (* owner binders stripped *)
  dvis : Ast.visibility;
  dunsafe : bool;
  dalias_head : bool;
  dhas_self : bool;
  dgroup : string;
  ddisplay : string;
  dwhere : string option; (* defining module, for imported defs *)
}

let strip_owner_params binders (sig_ : Ast.fn_sig) : Ast.fn_sig =
  {
    sig_ with
    Ast.params =
      List.filter
        (fun (p : Ast.param) ->
          match (p.pdesc, p.pty) with
          | Ast.Param_name id, Some ty
            when is_type_ty ty && List.mem id.name binders ->
              false
          | _ -> true)
        sig_.params;
  }

let head_args (owner : Ast.ty) =
  match owner.tdesc with Ast.Ty_applied (_, args) -> args | _ -> []

let owner_path (owner : Ast.ty) =
  match owner.tdesc with
  | Ast.Ty_name path | Ast.Ty_applied (path, _) ->
      List.map (fun id -> id.Ast.name) path
  | _ -> []

let rec bare_names (ty : Ast.ty) : Ast.ident list =
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> [ id ]
  | Ast.Ty_applied (_, args) -> List.concat_map bare_names args
  | Ast.Ty_pointer t | Ast.Ty_optional t | Ast.Ty_many_pointer t -> bare_names t
  | Ast.Ty_slice (_, t) -> bare_names t
  | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.concat_map bare_names ts
  | _ -> []

let param_name (p : Ast.param) =
  match p.pdesc with Ast.Param_name id -> Some id.name | _ -> None

let imported_defs ctx decls items =
  (* Imported definitions on the same owners, for cross-module
     duplicate and specialization checks inside one package. *)
  let imported_defs =
    List.concat_map
      (fun (canonical, members) ->
        let canonical =
          Option.value
            (List.assoc_opt canonical ctx.module_ids)
            ~default:canonical
        in
        if canonical = ctx.module_name then []
        else
          List.filter_map
            (fun (m : Hir.member) ->
              if not (String.contains m.mem_name '$') then None
              else
                let parts = String.split_on_char '$' m.mem_name in
                let owner_name, method_name =
                  match parts with
                  | owner :: rest ->
                      ( owner,
                        match List.rev rest with last :: _ -> last | [] -> "" )
                  | [] -> ("", "")
                in
                match m.mem_kind with
                | Hir.Member_template (titem, _) -> (
                    match titem.idesc with
                    | Ast.Item_fn f when f.fowner <> None ->
                        let owner = Option.get f.fowner in
                        let info =
                          resolve_owner ctx decls items (owner_path owner)
                        in
                        (* The defining module's identity for the owner
                           base, so grouping matches local definitions. *)
                        let group_base =
                          match info.okind with
                          | KAlias target -> (
                              match alias_pattern ctx decls items [] target with
                              | Some (oid, _) -> oid
                              | None -> canonical ^ "\x00" ^ owner_name)
                          | _ -> canonical ^ "\x00" ^ owner_name
                        in
                        let pattern =
                          match info.okind with
                          | KAlias target -> (
                              match alias_pattern ctx decls items [] target with
                              | Some (_, pat) -> pat
                              | None -> owner)
                          | _ -> owner
                        in
                        Some
                          {
                            dname = method_name;
                            dspan = f.fname.nspan;
                            dpattern = pattern;
                            dbinders = Ast.binder_names f.fowner_binders;
                            dsig =
                              strip_owner_params
                                (Ast.binder_names f.fowner_binders)
                                f.fsig;
                            dvis = f.fvis;
                            dunsafe = f.funsafe;
                            dalias_head =
                              (match info.okind with
                              | KAlias _ -> true
                              | _ -> false);
                            dhas_self =
                              List.exists
                                (fun (p : Ast.param) ->
                                  param_name p = Some "self")
                                f.fsig.params;
                            dgroup = group_base ^ "\x00" ^ method_name;
                            ddisplay =
                              Ast.ty_display f.fowner_binders owner
                              ^ "." ^ method_name;
                            dwhere = Some canonical;
                          }
                    | _ -> None)
                | Hir.Member_fn -> (
                    match m.mem_ty with
                    | Hir.Ty_fn fn_ty ->
                        let params =
                          List.map
                            (fun (name, ty, rest) ->
                              {
                                Ast.pdesc =
                                  (match name with
                                  | Some n ->
                                      Ast.Param_name
                                        {
                                          Ast.name = n;
                                          nspan = Va_base.Span.dummy;
                                        }
                                  | None -> Ast.Param_variadic);
                                pty =
                                  Some
                                    (Typeck_generic_imported.ast_of_hir_ty
                                       ~canonicals:
                                         (List.map fst ctx.user_modules)
                                       ty);
                                pcomptime = false;
                                prest = rest;
                                pspan = Va_base.Span.dummy;
                              })
                            fn_ty.params
                        in
                        let sig_ : Ast.fn_sig =
                          {
                            extern_linkage = None;
                            params;
                            ret =
                              Some
                                (Typeck_generic_imported.ast_of_hir_ty
                                   ~canonicals:(List.map fst ctx.user_modules)
                                   fn_ty.ret);
                            capture = None;
                          }
                        in
                        let pattern =
                          match params with
                          | first :: _ when param_name first = Some "self" -> (
                              match first.pty with
                              | Some { Ast.tdesc = Ast.Ty_pointer inner; _ } ->
                                  inner
                              | Some ty -> ty
                              | None ->
                                  {
                                    Ast.tdesc =
                                      Ast.Ty_name
                                        [
                                          {
                                            Ast.name = owner_name;
                                            nspan = Va_base.Span.dummy;
                                          };
                                        ];
                                    tspan = Va_base.Span.dummy;
                                  })
                          | _ ->
                              {
                                Ast.tdesc =
                                  Ast.Ty_name
                                    [
                                      {
                                        Ast.name = owner_name;
                                        nspan = Va_base.Span.dummy;
                                      };
                                    ];
                                tspan = Va_base.Span.dummy;
                              }
                        in
                        Some
                          {
                            dname = method_name;
                            dspan = Va_base.Span.dummy;
                            dpattern = pattern;
                            dbinders = [];
                            dsig = sig_;
                            dvis =
                              (match m.mem_vis with
                              | Hir.Pub -> Ast.Pub
                              | Hir.Private -> Ast.Private);
                            dunsafe = m.mem_unsafe;
                            dalias_head = false;
                            dhas_self =
                              (match params with
                              | first :: _ -> param_name first = Some "self"
                              | [] -> false);
                            dgroup =
                              (let info =
                                 resolve_owner ctx decls items
                                   (owner_path pattern)
                               in
                               match info.okind with
                               | KUnknown | KFunction | KValue ->
                                   canonical ^ "\x00" ^ owner_name
                               | KAlias target -> (
                                   match
                                     alias_pattern ctx decls items [] target
                                   with
                                   | Some (oid, _) -> oid
                                   | None -> info.oid)
                               | _ -> info.oid)
                              ^ "\x00" ^ method_name;
                            ddisplay = owner_name ^ "." ^ method_name;
                            dwhere = Some canonical;
                          }
                    | _ -> None)
                | _ -> None)
            members)
      ctx.user_modules
  in
  imported_defs

let check_pairs ~error local_defs imported_defs =
  (* Duplicate, overlap, alias-collision, and specialization checks.
     Local definitions are reported; imported ones only take part. *)
  let witness binders_a a binders_b b =
    let rec go (x : Ast.ty) (y : Ast.ty) : Ast.ty =
      let x_binder =
        match x.tdesc with
        | Ast.Ty_name [ id ] -> List.mem id.name binders_a
        | _ -> false
      in
      let y_binder =
        match y.tdesc with
        | Ast.Ty_name [ id ] -> List.mem id.name binders_b
        | _ -> false
      in
      if x_binder then y
      else if y_binder then x
      else
        match (x.tdesc, y.tdesc) with
        | Ast.Ty_applied (path, aa), Ast.Ty_applied (_, ab)
          when List.length aa = List.length ab ->
            {
              Ast.tdesc = Ast.Ty_applied (path, List.map2 go aa ab);
              tspan = x.tspan;
            }
        | Ast.Ty_pointer p, Ast.Ty_pointer q ->
            { Ast.tdesc = Ast.Ty_pointer (go p q); tspan = x.tspan }
        | Ast.Ty_optional p, Ast.Ty_optional q ->
            { Ast.tdesc = Ast.Ty_optional (go p q); tspan = x.tspan }
        | _ -> x
    in
    Ast.ty_display [] (go a b)
  in
  let check_pair (local : defn) (other : defn) =
    if local.dgroup = other.dgroup then
      let overlap =
        P.patterns_overlap ~binders_a:local.dbinders local.dpattern
          ~binders_b:other.dbinders other.dpattern
      in
      if overlap then
        if
          (local.dalias_head || other.dalias_head)
          && ((local.dhas_self && other.dhas_self)
             || (not local.dhas_self) && (not other.dhas_self)
                && P.specificity ~binders_a:local.dbinders local.dpattern
                     ~binders_b:other.dbinders other.dpattern
                   = P.Equal)
        then
          let alias_def, plain_def =
            if local.dalias_head then (local, other) else (other, local)
          in
          error "E0201" local.dspan
            (Printf.sprintf
               "`%s` is `%s`, which already has a method `%s` \
                from                 `%s`%s; an alias definition cannot \
                specialize it, write                 `%s.%s` to specialize it"
               (match String.split_on_char '.' alias_def.ddisplay with
               | head :: _ -> head
               | [] -> alias_def.ddisplay)
               (Ast.ty_display [] alias_def.dpattern)
               local.dname plain_def.ddisplay
               (match plain_def.dwhere with Some m -> " in " ^ m | None -> "")
               (Ast.ty_display [] alias_def.dpattern)
               local.dname)
        else
          match
            P.specificity ~binders_a:local.dbinders local.dpattern
              ~binders_b:other.dbinders other.dpattern
          with
          | P.Equal ->
              error "E0201" local.dspan
                (Printf.sprintf "`%s` already has a method `%s`%s%s"
                   (Ast.ty_display [] local.dpattern)
                   local.dname
                   (match other.dwhere with
                   | Some m -> ", defined in " ^ m
                   | None -> ", defined earlier in this module")
                   (if local.dvis <> other.dvis then
                      "; visibility does not make it a different method"
                    else ""))
          | P.Incomparable ->
              error "E0324" local.dspan
                (Printf.sprintf
                   "`%s` overlaps `%s`%s; both match `%s` and \
                    neither                     is more specific"
                   local.ddisplay other.ddisplay
                   (match other.dwhere with Some m -> " in " ^ m | None -> "")
                   (witness local.dbinders local.dpattern other.dbinders
                      other.dpattern))
          | P.More_specific | P.Less_specific -> (
              let spec, general =
                if
                  P.specificity ~binders_a:local.dbinders local.dpattern
                    ~binders_b:other.dbinders other.dpattern
                  = P.More_specific
                then (local, other)
                else (other, local)
              in
              match
                P.match_pattern ~binders:general.dbinders ~rigid:spec.dbinders
                  general.dpattern spec.dpattern
              with
              | Some subst -> (
                  match
                    P.signature_difference ~general_sig:general.dsig
                      ~general_unsafe:general.dunsafe ~general_vis:general.dvis
                      ~subst ~spec_sig:spec.dsig ~spec_unsafe:spec.dunsafe
                      ~spec_vis:spec.dvis
                  with
                  | Some diff ->
                      error "E0324" local.dspan
                        (Printf.sprintf
                           "specialization `%s` must keep the \
                            signature                             of `%s` \
                            exactly: %s. A specialization \
                            changes                             the \
                            implementation only"
                           spec.ddisplay general.ddisplay diff)
                  | None -> ())
              | None -> ())
  in
  List.iteri
    (fun i local ->
      List.iteri
        (fun j other -> if j < i then check_pair local other)
        local_defs;
      List.iter (check_pair local) imported_defs)
    local_defs
