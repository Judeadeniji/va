open Typeck_state

(** Cross-module metadata, carried properly in [Hir.member] values.

    A lowered module exports [Hir.member] records: name, type, visibility, and
    kind (binding kind + initializer + evaluated const value, struct fields +
    layout, enum variants, alias). Importers receive those members keyed by the
    canonical path of the defining file, so nominal identity is
    [Ty_named [canonical_path; name]] and never depends on which import literal
    spelling reached the file. *)

let rec const_of_value = function
  | Typeck_comptime.VInt n -> Hir.CInt n
  | Typeck_comptime.VFloat f -> Hir.CFloat f
  | Typeck_comptime.VBool b -> Hir.CBool b
  | Typeck_comptime.VStr s -> Hir.CStr s
  | Typeck_comptime.VArray values -> Hir.CArray (List.map const_of_value values)
  | Typeck_comptime.VVec (lane, values) ->
      Hir.CVec (lane, List.map const_of_value values)
  | Typeck_comptime.VRecord (name, fields) ->
      Hir.CRecord (name, List.map (fun (n, v) -> (n, const_of_value v)) fields)

let rec value_of_const = function
  | Hir.CInt n -> Typeck_comptime.VInt n
  | Hir.CFloat f -> Typeck_comptime.VFloat f
  | Hir.CBool b -> Typeck_comptime.VBool b
  | Hir.CStr s -> Typeck_comptime.VStr s
  | Hir.CArray values -> Typeck_comptime.VArray (List.map value_of_const values)
  | Hir.CVec (lane, values) ->
      Typeck_comptime.VVec (lane, List.map value_of_const values)
  | Hir.CRecord (name, fields) ->
      Typeck_comptime.VRecord
        (name, List.map (fun (n, v) -> (n, value_of_const v)) fields)

(* Single-item re-export target: [pub const X = inner.X] (or a chain
   through module re-exports) resolves to the original declaration.
   Returns the defining module's canonical identity, the original
   name, and the original member. Variable bindings and module
   re-exports are not single-item re-exports: a [var] alias would
   observe mutations a const copy would not. *)
type reexport_target = {
  rt_module : string;
  rt_name : string;
  rt_member : Hir.member;
}

let members_of_canonical user_modules canonical =
  List.find_map
    (fun (_, c, _, members) -> if c = canonical then Some members else None)
    user_modules

let rec resolve_member_in user_modules canonical name depth =
  if depth > 16 then None
  else
    match members_of_canonical user_modules canonical with
    | None -> None
    | Some members -> (
        match
          List.find_opt (fun (m : Hir.member) -> m.Hir.mem_name = name) members
        with
        | None -> None
        | Some m -> (
            match m.Hir.mem_kind with
            | Hir.Member_reexport { target_module; target_name } ->
                resolve_member_in user_modules target_module target_name
                  (depth + 1)
            | Hir.Member_binding { bkind = Hir.Bind_var; _ } -> None
            | Hir.Member_binding { breexport = Some _; _ } -> None
            | Hir.Member_fn | Hir.Member_template _ | Hir.Member_binding _
            | Hir.Member_struct _ | Hir.Member_enum _ | Hir.Member_alias ->
                Some { rt_module = canonical; rt_name = name; rt_member = m }))

let resolve_reexport_path ~user_modules ~import_aliases = function
  | alias :: (_ :: _ as rest) -> (
      let literal =
        match List.assoc_opt alias import_aliases with
        | Some literal -> Some literal
        | None ->
            (* HIR initializers carry the import literal or canonical
               module as path head, not the written alias. *)
            if
              List.exists
                (fun (lit, canonical, _, _) ->
                  lit = alias || canonical = alias
                  || normalize_module_id lit = normalize_module_id alias)
                user_modules
            then Some alias
            else None
      in
      match literal with
      | None -> None
      | Some literal -> (
          match
            List.find_opt
              (fun (lit, canonical, _, _) ->
                lit = literal || canonical = literal
                || normalize_module_id lit = normalize_module_id literal)
              user_modules
          with
          | None -> None
          | Some (_, canonical, _, _) ->
              let rec walk canonical = function
                | [ name ] -> resolve_member_in user_modules canonical name 0
                | member :: more -> (
                    match members_of_canonical user_modules canonical with
                    | None -> None
                    | Some members -> (
                        match
                          List.find_opt
                            (fun (m : Hir.member) -> m.Hir.mem_name = member)
                            members
                        with
                        | Some
                            {
                              Hir.mem_kind =
                                Hir.Member_binding
                                  { breexport = Some target; _ };
                              _;
                            } ->
                            walk target more
                        | _ -> None))
                | [] -> None
              in
              walk canonical rest))
  | _ -> None

(* Same resolution over processed imports ([ctx.user_modules] keyed by
   literal and canonical, members already qualified), for bare local
   uses of a re-export declared in this module. *)
let resolve_reexport_path_qualified ~user_modules ~import_aliases ~module_ids
    path =
  match path with
  | alias :: (_ :: _ as rest) -> (
      let canonical_opt =
        match List.assoc_opt alias import_aliases with
        | Some literal ->
            Some
              (Option.value
                 (List.assoc_opt literal module_ids)
                 ~default:literal)
        | None -> if List.mem_assoc alias user_modules then Some alias else None
      in
      match canonical_opt with
      | None -> None
      | Some canonical ->
          let members_of canonical = List.assoc_opt canonical user_modules in
          let rec resolve_in canonical name depth =
            if depth > 16 then None
            else
              match members_of canonical with
              | None -> None
              | Some members -> (
                  match
                    List.find_opt
                      (fun (m : Hir.member) -> m.Hir.mem_name = name)
                      members
                  with
                  | None -> None
                  | Some m -> (
                      match m.Hir.mem_kind with
                      | Hir.Member_reexport { target_module; target_name } ->
                          resolve_in target_module target_name (depth + 1)
                      | Hir.Member_binding { bkind = Hir.Bind_var; _ } -> None
                      | Hir.Member_binding { breexport = Some _; _ } -> None
                      | Hir.Member_fn | Hir.Member_template _
                      | Hir.Member_binding _ | Hir.Member_struct _
                      | Hir.Member_enum _ | Hir.Member_alias ->
                          Some
                            {
                              rt_module = canonical;
                              rt_name = name;
                              rt_member = m;
                            }))
          in
          let rec walk canonical = function
            | [ name ] -> resolve_in canonical name 0
            | member :: more -> (
                match members_of canonical with
                | None -> None
                | Some members -> (
                    match
                      List.find_opt
                        (fun (m : Hir.member) -> m.Hir.mem_name = member)
                        members
                    with
                    | Some
                        {
                          Hir.mem_kind =
                            Hir.Member_binding { breexport = Some target; _ };
                          _;
                        } ->
                        walk target more
                    | _ -> None))
            | [] -> None
          in
          walk canonical rest)
  | _ -> None

(* The canonical module a written path names as a namespace:
   [mem] through an import alias, [mem.heap] through a module
   re-export chain. [None] when the path names a declaration or
   nothing. For local [const heap = mem.heap] bindings. *)
let resolve_namespace_path_qualified ~user_modules ~import_aliases ~module_ids
    path =
  match path with
  | [] -> None
  | alias :: rest -> (
      let canonical_opt =
        match List.assoc_opt alias import_aliases with
        | Some literal ->
            Some
              (Option.value
                 (List.assoc_opt literal module_ids)
                 ~default:literal)
        | None -> if List.mem_assoc alias user_modules then Some alias else None
      in
      match canonical_opt with
      | None -> None
      | Some canonical ->
          let rec walk canonical = function
            | [] -> Some canonical
            | member :: more -> (
                match List.assoc_opt canonical user_modules with
                | None -> None
                | Some members -> (
                    match
                      List.find_opt
                        (fun (m : Hir.member) -> m.Hir.mem_name = member)
                        members
                    with
                    | Some
                        {
                          Hir.mem_kind =
                            Hir.Member_binding { breexport = Some target; _ };
                          _;
                        } ->
                        walk target more
                    | _ -> None))
          in
          walk canonical rest)

let path_of_hir_init (e : Hir.expr) =
  let rec go (e : Hir.expr) =
    match e.Hir.edesc with
    | Hir.Expr_name names -> Some names
    | Hir.Expr_field (recv, field) ->
        Option.map (fun path -> path @ [ field ]) (go recv)
    | _ -> None
  in
  go e

(* Exports of a freshly checked module. [reexport_of] maps a binding
   initializer that is just an imported module name to that module's
   canonical path, so re-export chains resolve in importers. *)
let exports_of_items ~reexport_of ~reexport_literal ?(user_modules = [])
    ?(import_aliases = []) ?(templates = []) ?(must_consume = [])
    ?(template_env = { Hir.tenv_members = []; tenv_imports = [] }) items
    comptime_consts const_widths =
  let mc_of name =
    List.find_opt
      (fun (d : Hir.must_consume_decl) ->
        match List.rev d.mc_path with last :: _ -> last = name | [] -> false)
      must_consume
  in
  let template_members =
    List.filter_map
      (fun (item : Va_syntax.Ast.item) ->
        match item.idesc with
        | Va_syntax.Ast.Item_fn f
          when Typeck_generic_state.type_params_of f.fsig <> [] ->
            Some
              {
                Hir.mem_name =
                  Va_syntax.Ast.fn_symbol_name f.fowner f.fowner_binders f.fname;
                mem_ty =
                  (if Typeck_generic_state.ret_is_type f.fsig then Hir.Ty_type
                   else Hir.Ty_invalid);
                mem_vis =
                  (match f.fvis with
                  | Va_syntax.Ast.Private -> Hir.Private
                  | Va_syntax.Ast.Pub -> Hir.Pub);
                mem_kind = Hir.Member_template (item, template_env);
                mem_unsafe = false;
                mem_guard = None;
                mem_must_consume =
                  mc_of
                    (match
                       String.split_on_char '$'
                         (Va_syntax.Ast.fn_symbol_name f.fowner f.fowner_binders
                            f.fname)
                     with
                    | base :: _ -> base
                    | [] -> f.fname.name);
              }
        | _ -> None)
      templates
  in
  template_members
  @ List.filter_map
      (fun (item : Hir.item) ->
        match item.Hir.idesc with
        | Hir.Item_fn
            { fname; fparams; fret; fvariadic; fvis; funsafe; fguard; _ } ->
            Some
              {
                Hir.mem_name = fname;
                mem_ty =
                  Hir.Ty_fn
                    {
                      Hir.params =
                        List.map
                          (fun (p : Hir.param) ->
                            (p.Hir.pname, p.Hir.pty, p.Hir.prest))
                          fparams;
                      ret = fret;
                      variadic = fvariadic;
                      comptime_params =
                        List.filter_map
                          (fun (p : Hir.param) ->
                            if p.Hir.pcomptime then p.Hir.pname else None)
                          fparams;
                    };
                mem_vis = fvis;
                mem_kind = Hir.Member_fn;
                mem_unsafe = funsafe;
                mem_guard = fguard;
                mem_must_consume = None;
              }
        | Hir.Item_binding { bkind; bpattern; bty; binit; bvis } -> (
            match bpattern.Hir.pdesc with
            | Hir.Pat_name name ->
                let breexport =
                  match binit with
                  | Some { Hir.edesc = Hir.Expr_name [ alias ]; _ } ->
                      reexport_of alias
                  | Some
                      {
                        Hir.edesc = Hir.Expr_intrinsic ("import", _, _, _);
                        ety = Hir.Ty_module literal;
                        _;
                      } ->
                      (* [pub const m = @import("./x")] re-exports directly. *)
                      reexport_literal literal
                  | _ -> None
                in
                let bconst =
                  match List.assoc_opt name comptime_consts with
                  | Some value ->
                      Some
                        (const_of_value value, List.assoc_opt name const_widths)
                  | None -> None
                in
                let single =
                  match (bkind, binit) with
                  | Hir.Bind_var, _ | _, None -> None
                  | _, Some init -> (
                      match path_of_hir_init init with
                      | Some (_ :: _ :: _ as path) ->
                          resolve_reexport_path ~user_modules ~import_aliases
                            path
                      | _ -> None)
                in
                Some
                  {
                    Hir.mem_name = name;
                    mem_ty =
                      (match (breexport, single) with
                      | Some canonical, _ -> Hir.Ty_module canonical
                      | None, Some target
                        when bty = Hir.Ty_invalid || bty = Hir.Ty_type ->
                          target.rt_member.Hir.mem_ty
                      | None, _ -> bty);
                    mem_vis = bvis;
                    mem_kind =
                      (match single with
                      | Some target ->
                          Hir.Member_reexport
                            {
                              target_module = target.rt_module;
                              target_name = target.rt_name;
                            }
                      | None ->
                          Hir.Member_binding { bkind; binit; bconst; breexport });
                    mem_unsafe = false;
                    mem_guard = None;
                    (* A re-exported handle type carries its
                       declaration on the member, so an importer that
                       never spells the type still enforces it. *)
                    mem_must_consume =
                      (match single with
                      | Some target -> (
                          match target.rt_member.Hir.mem_must_consume with
                          | Some _ as decl -> decl
                          | None -> mc_of name)
                      | None -> None);
                  }
            | _ -> None)
        | Hir.Item_struct { sname; svis; sfields; slayout; ssynchronized } ->
            Some
              {
                Hir.mem_name = sname;
                mem_ty = Hir.Ty_type;
                mem_vis = svis;
                mem_kind = Hir.Member_struct (sfields, slayout, ssynchronized);
                mem_unsafe = false;
                mem_guard = None;
                mem_must_consume = mc_of sname;
              }
        | Hir.Item_enum { ename; evis; eerror; evariants; _ } ->
            Some
              {
                Hir.mem_name = ename;
                mem_ty = Hir.Ty_type;
                mem_vis = evis;
                mem_kind = Hir.Member_enum (eerror, evariants);
                mem_unsafe = false;
                mem_guard = None;
                mem_must_consume = mc_of ename;
              }
        | Hir.Item_type_alias { tname; tvis; tty } ->
            Some
              {
                Hir.mem_name = tname;
                mem_ty = tty;
                mem_vis = tvis;
                mem_kind = Hir.Member_alias;
                mem_unsafe = false;
                mem_guard = None;
                mem_must_consume = None;
              }
        | Hir.Item_test _ | Hir.Item_pruned | Hir.Item_invalid -> None)
      items

(* Qualify bare nominal types belonging to [module_id] inside a type
   coming from that module. Types already qualified (imported by that
   module from elsewhere) and stdlib types are left alone. *)
let rec qualify_ty module_id type_names ty =
  let module_id =
    match String.split_on_char '/' module_id with
    | pkg :: _ :: _
      when List.mem pkg
             [
               "mem";
               "collections";
               "string";
               "fmt";
               "io";
               "fs";
               "math";
               "os";
               "process";
               "time";
               "thread";
               "sync";
               "backdrop";
               "testing";
             ] ->
        pkg
    | _ -> module_id
  in
  let qualify = qualify_ty module_id type_names in
  match ty with
  | Hir.Ty_named [ name ]
    when List.mem name type_names && not (String.contains name '$') ->
      Hir.Ty_named [ module_id; name ]
  | Hir.Ty_optional t -> Hir.Ty_optional (qualify t)
  | Hir.Ty_pointer t -> Hir.Ty_pointer (qualify t)
  | Hir.Ty_many_pointer t -> Hir.Ty_many_pointer (qualify t)
  | Hir.Ty_sentinel_pointer (s, t) -> Hir.Ty_sentinel_pointer (s, qualify t)
  | Hir.Ty_slice (t, c) -> Hir.Ty_slice (qualify t, c)
  | Hir.Ty_array (n, t) -> Hir.Ty_array (n, qualify t)
  | Hir.Ty_vec (t, n) -> Hir.Ty_vec (qualify t, n)
  | Hir.Ty_tuple ts -> Hir.Ty_tuple (List.map qualify ts)
  | Hir.Ty_range t -> Hir.Ty_range (qualify t)
  | Hir.Ty_record fields ->
      Hir.Ty_record (List.map (fun (n, t, o) -> (n, qualify t, o)) fields)
  | Hir.Ty_fn f ->
      Hir.Ty_fn
        {
          f with
          Hir.params =
            List.map (fun (n, t, r) -> (n, qualify t, r)) f.Hir.params;
          ret = qualify f.Hir.ret;
        }
  | Hir.Ty_union members -> Hir.Ty_union (List.map qualify members)
  | Hir.Ty_error_union (success, set) ->
      Hir.Ty_error_union
        ( qualify success,
          List.map
            (function
              | [ name ] when List.mem name type_names -> [ module_id; name ]
              | path -> path)
            set )
  | Hir.Ty_join_handle t -> Hir.Ty_join_handle (qualify t)
  | Hir.Ty_named [ m; name ] -> (
      match String.split_on_char '/' m with
      | pkg :: _ :: _
        when List.mem pkg
               [
                 "mem";
                 "collections";
                 "string";
                 "fmt";
                 "io";
                 "fs";
                 "math";
                 "os";
                 "process";
                 "time";
                 "thread";
                 "sync";
                 "backdrop";
                 "testing";
               ] ->
          Hir.Ty_named [ pkg; name ]
      | _ -> ty)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      ty

let qualify_fields module_id type_names fields =
  List.map
    (fun (f : Hir.field) ->
      { f with Hir.fty = qualify_ty module_id type_names f.Hir.fty })
    fields

type imported = {
  user_modules : (string * Hir.member list) list;
  module_ids : (string * string) list;
  same_package_modules : string list;
  imported_structs : (string * Hir.field list) list;
  imported_enums : (string * bool * Hir.variant list * Hir.visibility) list;
  imported_aliases : (string * Hir.ty * Hir.visibility) list;
  struct_layouts : (string * Hir.layout) list;
  comptime_consts : (string * Typeck_comptime.value) list;
  comptime_widths : (string * string) list;
  synchronized_types : string list list;
  must_consume_decls : Hir.must_consume_decl list;
}

(* [user_modules] maps each import literal to the canonical path of the
   defining file and its exported members. Members are qualified by
   canonical path; declaration lists are derived from member kinds;
   comptime consts are seeded under ["alias.NAME"] keys, following
   re-export chains (["alias.reexport.NAME"]). *)
let process_imports ~user_modules ~import_aliases =
  (* Transitive imports arrive once per import path, so a diamond
     graph duplicates modules exponentially: importing sync and
     thread handed the user module 6992 entries and 306k members
     for about forty real modules, and every name lookup scanned
     them. One entry per (literal, canonical) pair is exact: the
     same module under two spellings keeps both keys, duplicates
     of the same spelling carry identical members. *)
  let user_modules =
    let seen = Hashtbl.create 256 in
    List.filter
      (fun (literal, canonical, _, _) ->
        let key = (literal, canonical) in
        if Hashtbl.mem seen key then false
        else (
          Hashtbl.add seen key ();
          true))
      user_modules
  in
  let modules =
    List.map
      (fun (literal, canonical, same_package, members) ->
        let type_names =
          List.filter_map
            (fun (m : Hir.member) ->
              match m.Hir.mem_kind with
              | Hir.Member_struct _ | Hir.Member_enum _ | Hir.Member_alias ->
                  Some m.Hir.mem_name
              | Hir.Member_fn | Hir.Member_binding _ | Hir.Member_template _
              | Hir.Member_reexport _ ->
                  None)
            members
        in
        let members =
          List.map
            (fun (m : Hir.member) ->
              let mem_kind =
                match m.Hir.mem_kind with
                | Hir.Member_struct (fields, layout, synchronized) ->
                    Hir.Member_struct
                      ( qualify_fields canonical type_names fields,
                        layout,
                        synchronized )
                | Hir.Member_enum (is_error, variants) ->
                    Hir.Member_enum
                      ( is_error,
                        List.map
                          (fun (v : Hir.variant) ->
                            {
                              v with
                              Hir.vpayload =
                                qualify_fields canonical type_names
                                  v.Hir.vpayload;
                            })
                          variants )
                | Hir.Member_fn | Hir.Member_binding _ | Hir.Member_alias
                | Hir.Member_template _ | Hir.Member_reexport _ ->
                    m.Hir.mem_kind
              in
              {
                m with
                Hir.mem_ty = qualify_ty canonical type_names m.Hir.mem_ty;
                mem_kind;
              })
            members
        in
        (literal, canonical, same_package, members))
      user_modules
  in
  let user_modules =
    let seen = Hashtbl.create 256 in
    List.concat_map
      (fun (literal, canonical, same_package, members) ->
        ignore same_package;
        List.filter_map
          (fun key ->
            if Hashtbl.mem seen key then None
            else (
              Hashtbl.add seen key ();
              Some (key, members)))
          [ literal; canonical ])
      modules
  in
  (* Derived tables are keyed by canonical identity, so one entry
     per canonical module is exact there. *)
  let modules_by_canonical =
    let seen = Hashtbl.create 256 in
    List.filter
      (fun (_, canonical, _, _) ->
        if Hashtbl.mem seen canonical then false
        else (
          Hashtbl.add seen canonical ();
          true))
      modules
  in
  let module_ids =
    List.map (fun (literal, canonical, _, _) -> (literal, canonical)) modules
  in
  (* Re-export targets are looked up once per derived table
     (structs, layouts, enums, aliases, synchronized, consts);
     index members by canonical identity and name once instead of
     rescanning every module for each lookup. *)
  let member_index = Hashtbl.create 512 in
  List.iter
    (fun (_, canonical, _, members) ->
      List.iter
        (fun (m : Hir.member) ->
          Hashtbl.replace member_index (canonical, m.Hir.mem_name) m)
        members)
    modules;
  let target_member (m : Hir.member) =
    match m.Hir.mem_kind with
    | Hir.Member_reexport { target_module; target_name } ->
        Hashtbl.find_opt member_index (target_module, target_name)
    | _ -> None
  in
  let imported_structs =
    List.concat_map
      (fun (_, canonical, _, members) ->
        List.filter_map
          (fun (m : Hir.member) ->
            match m.Hir.mem_kind with
            | Hir.Member_struct (fields, _, _) ->
                Some (imported_key canonical m.Hir.mem_name, fields)
            | Hir.Member_reexport _ -> (
                match target_member m with
                | Some { Hir.mem_kind = Hir.Member_struct (fields, _, _); _ } ->
                    Some (imported_key canonical m.Hir.mem_name, fields)
                | _ -> None)
            | _ -> None)
          members)
      modules_by_canonical
  in
  let struct_layouts =
    List.concat_map
      (fun (_, canonical, _, members) ->
        List.filter_map
          (fun (m : Hir.member) ->
            match m.Hir.mem_kind with
            | Hir.Member_struct (_, layout, _) ->
                Some (imported_key canonical m.Hir.mem_name, layout)
            | Hir.Member_reexport _ -> (
                match target_member m with
                | Some { Hir.mem_kind = Hir.Member_struct (_, layout, _); _ } ->
                    Some (imported_key canonical m.Hir.mem_name, layout)
                | _ -> None)
            | _ -> None)
          members)
      modules_by_canonical
  in
  let imported_enums =
    List.concat_map
      (fun (_, canonical, _, members) ->
        List.filter_map
          (fun (m : Hir.member) ->
            match m.Hir.mem_kind with
            | Hir.Member_enum (is_error, variants) ->
                Some
                  ( imported_key canonical m.Hir.mem_name,
                    is_error,
                    variants,
                    m.Hir.mem_vis )
            | Hir.Member_reexport _ -> (
                match target_member m with
                | Some
                    { Hir.mem_kind = Hir.Member_enum (is_error, variants); _ }
                  ->
                    Some
                      ( imported_key canonical m.Hir.mem_name,
                        is_error,
                        variants,
                        m.Hir.mem_vis )
                | _ -> None)
            | _ -> None)
          members)
      modules_by_canonical
  in
  let imported_aliases =
    List.concat_map
      (fun (_, canonical, _, members) ->
        List.filter_map
          (fun (m : Hir.member) ->
            match m.Hir.mem_kind with
            | Hir.Member_alias ->
                Some
                  ( imported_key canonical m.Hir.mem_name,
                    m.Hir.mem_ty,
                    m.Hir.mem_vis )
            | Hir.Member_reexport _ -> (
                match target_member m with
                | Some { Hir.mem_kind = Hir.Member_alias; mem_ty; _ } ->
                    Some
                      ( imported_key canonical m.Hir.mem_name,
                        mem_ty,
                        m.Hir.mem_vis )
                | _ -> None)
            | _ -> None)
          members)
      modules_by_canonical
  in
  let members_of_canonical canonical =
    List.find_map
      (fun (_, c, _, members) -> if c = canonical then Some members else None)
      modules
  in
  let rec const_entries prefix members depth =
    if depth > 16 then []
    else
      List.concat_map
        (fun (m : Hir.member) ->
          match m.Hir.mem_kind with
          | Hir.Member_binding { bconst; breexport; _ } ->
              let here =
                match bconst with
                | Some (value, width) ->
                    [
                      ( prefix ^ "." ^ m.Hir.mem_name,
                        value_of_const value,
                        width );
                    ]
                | None -> []
              in
              let chained =
                match breexport with
                | Some canonical -> (
                    match members_of_canonical canonical with
                    | Some target ->
                        const_entries
                          (prefix ^ "." ^ m.Hir.mem_name)
                          target (depth + 1)
                    | None -> [])
                | None -> []
              in
              here @ chained
          | Hir.Member_reexport _ -> (
              match target_member m with
              | Some
                  {
                    Hir.mem_kind =
                      Hir.Member_binding { bconst = Some (value, width); _ };
                    _;
                  } ->
                  [
                    (prefix ^ "." ^ m.Hir.mem_name, value_of_const value, width);
                  ]
              | _ -> [])
          | Hir.Member_fn | Hir.Member_struct _ | Hir.Member_enum _
          | Hir.Member_alias | Hir.Member_template _ ->
              [])
        members
  in
  let comptime_entries =
    List.concat_map
      (fun (alias, literal) ->
        match List.find_opt (fun (lit, _, _, _) -> lit = literal) modules with
        | Some (_, _, _, members) -> const_entries alias members 0
        | None -> [])
      import_aliases
  in
  {
    user_modules;
    module_ids;
    same_package_modules =
      List.filter_map
        (fun (_, canonical, same_package, _) ->
          if same_package then Some canonical else None)
        modules_by_canonical;
    imported_structs;
    imported_enums;
    imported_aliases;
    struct_layouts;
    comptime_consts =
      List.map (fun (name, value, _) -> (name, value)) comptime_entries;
    comptime_widths =
      List.filter_map
        (fun (name, _, width) -> Option.map (fun w -> (name, w)) width)
        comptime_entries;
    synchronized_types =
      List.concat_map
        (fun (_, canonical, _, members) ->
          List.filter_map
            (fun (m : Hir.member) ->
              match m.Hir.mem_kind with
              | Hir.Member_struct (_, _, true) ->
                  Some [ canonical; m.Hir.mem_name ]
              | Hir.Member_reexport _ -> (
                  match target_member m with
                  | Some { Hir.mem_kind = Hir.Member_struct (_, _, true); _ } ->
                      Some [ canonical; m.Hir.mem_name ]
                  | _ -> None)
              | Hir.Member_struct (_, _, false)
              | Hir.Member_fn | Hir.Member_binding _ | Hir.Member_enum _
              | Hir.Member_alias | Hir.Member_template _ ->
                  None)
            members)
        modules_by_canonical;
    must_consume_decls =
      List.sort_uniq compare
        (List.concat_map
           (fun (_, canonical, _, members) ->
             List.filter_map
               (fun (m : Hir.member) ->
                 match m.Hir.mem_must_consume with
                 | Some decl ->
                     Some
                       { decl with Hir.mc_path = [ canonical; m.Hir.mem_name ] }
                 | None -> (
                     match m.Hir.mem_kind with
                     | Hir.Member_reexport _ -> (
                         match target_member m with
                         | Some target -> target.Hir.mem_must_consume
                         | None -> None)
                     | _ -> None))
               members)
           modules_by_canonical);
  }

(* Type-function templates reachable from this module's imports.
   Returns access paths for visible templates (direct and through
   re-export chains, so diamond imports resolve to one identity) plus
   internal paths for every template, including private helpers a
   public template body may call, and alias paths mapping written
   module paths to canonical identities. *)
let imported_templates ~user_modules ~import_aliases =
  let module Ast = Va_syntax.Ast in
  let modules =
    List.fold_left
      (fun acc (literal, canonical, same_package, members) ->
        if List.exists (fun (_, c, _, _) -> c = canonical) acc then acc
        else (literal, canonical, same_package, members) :: acc)
      [] user_modules
  in
  let members_of canonical =
    List.find_map
      (fun (_, c, _, members) -> if c = canonical then Some members else None)
      modules
  in
  let template_of canonical display (m : Hir.member) =
    match m.Hir.mem_kind with
    | Hir.Member_template (item, env) -> (
        match item.Ast.idesc with
        | Ast.Item_fn f -> (
            match f.fbody with
            | Some body ->
                Some
                  {
                    Typeck_generic_state.tname = m.mem_name;
                    tkey = canonical ^ "\x00" ^ m.mem_name;
                    tdisplay = display;
                    tmodule = Some canonical;
                    tenv_members = env.tenv_members;
                    tenv_imports = env.tenv_imports;
                    tvis = f.fvis;
                    titem = item;
                    tsig = f.fsig;
                    tbody = body;
                    ttype_params = Typeck_generic_state.type_params_of f.fsig;
                    towner = f.fowner;
                    tbinders = Ast.binder_names f.fowner_binders;
                    tret_type = Typeck_generic_state.ret_is_type f.fsig;
                  }
            | None -> None)
        | _ -> None)
    | _ -> None
  in
  let visible vis = match vis with Hir.Pub -> true | Hir.Private -> false in
  let rec walk prefix canonical depth =
    if depth > 16 then ([], [])
    else
      match members_of canonical with
      | None -> ([], [])
      | Some members ->
          List.fold_left
            (fun (paths, aliases) (m : Hir.member) ->
              match m.mem_kind with
              | Hir.Member_template _ ->
                  if visible m.mem_vis then
                    match
                      template_of canonical
                        (String.concat "." (prefix @ [ m.mem_name ]))
                        m
                    with
                    | Some t -> ((prefix @ [ m.mem_name ], t) :: paths, aliases)
                    | None -> (paths, aliases)
                  else (paths, aliases)
              | Hir.Member_binding { breexport = Some target; _ } ->
                  if visible m.mem_vis then
                    let sub_paths, sub_aliases =
                      walk (prefix @ [ m.mem_name ]) target (depth + 1)
                    in
                    ( sub_paths @ paths,
                      ((prefix @ [ m.mem_name ], target) :: sub_aliases)
                      @ aliases )
                  else (paths, aliases)
              | Hir.Member_reexport { target_module; target_name } ->
                  if visible m.mem_vis then
                    match members_of target_module with
                    | Some tmembers -> (
                        match
                          List.find_opt
                            (fun (tm : Hir.member) -> tm.mem_name = target_name)
                            tmembers
                        with
                        | Some tm -> (
                            match
                              template_of target_module
                                (String.concat "." (prefix @ [ m.mem_name ]))
                                tm
                            with
                            | Some t ->
                                ((prefix @ [ m.mem_name ], t) :: paths, aliases)
                            | None -> (paths, aliases))
                        | None -> (paths, aliases))
                    | None -> (paths, aliases)
                  else (paths, aliases)
              | _ -> (paths, aliases))
            ([], []) members
  in
  let visible_paths, alias_paths =
    List.fold_left
      (fun (paths, aliases) (alias, literal) ->
        match
          List.find_opt (fun (lit, _, _, _) -> lit = literal) user_modules
        with
        | Some (_, canonical, _, _) ->
            let sub_paths, sub_aliases = walk [ alias ] canonical 0 in
            ( sub_paths @ paths,
              (([ alias ], canonical) :: sub_aliases) @ aliases )
        | None -> (paths, aliases))
      ([], []) import_aliases
  in
  let internal_paths =
    List.concat_map
      (fun (_, canonical, _, members) ->
        List.filter_map
          (fun (m : Hir.member) ->
            match template_of canonical m.mem_name m with
            | Some t -> Some ([ "\x00" ^ canonical; m.mem_name ], t)
            | None -> None)
          members)
      modules
  in
  (visible_paths @ internal_paths, alias_paths)
