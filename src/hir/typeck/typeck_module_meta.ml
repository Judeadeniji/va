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
  | Typeck_comptime.VRecord (name, fields) ->
      Hir.CRecord (name, List.map (fun (n, v) -> (n, const_of_value v)) fields)

let rec value_of_const = function
  | Hir.CInt n -> Typeck_comptime.VInt n
  | Hir.CFloat f -> Typeck_comptime.VFloat f
  | Hir.CBool b -> Typeck_comptime.VBool b
  | Hir.CStr s -> Typeck_comptime.VStr s
  | Hir.CArray values -> Typeck_comptime.VArray (List.map value_of_const values)
  | Hir.CRecord (name, fields) ->
      Typeck_comptime.VRecord
        (name, List.map (fun (n, v) -> (n, value_of_const v)) fields)

(* Exports of a freshly checked module. [reexport_of] maps a binding
   initializer that is just an imported module name to that module's
   canonical path, so re-export chains resolve in importers. *)
let exports_of_items ~reexport_of ~reexport_literal items comptime_consts
    const_widths =
  List.filter_map
    (fun (item : Hir.item) ->
      match item.Hir.idesc with
      | Hir.Item_fn { fname; fparams; fret; fvariadic; fvis; _ } ->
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
                    Some (const_of_value value, List.assoc_opt name const_widths)
                | None -> None
              in
              Some
                {
                  Hir.mem_name = name;
                  mem_ty =
                    (match breexport with
                    | Some canonical -> Hir.Ty_module canonical
                    | None -> bty);
                  mem_vis = bvis;
                  mem_kind =
                    Hir.Member_binding { bkind; binit; bconst; breexport };
                }
          | _ -> None)
      | Hir.Item_struct { sname; svis; sfields; slayout } ->
          Some
            {
              Hir.mem_name = sname;
              mem_ty = Hir.Ty_type;
              mem_vis = svis;
              mem_kind = Hir.Member_struct (sfields, slayout);
            }
      | Hir.Item_enum { ename; evis; eerror; evariants; _ } ->
          Some
            {
              Hir.mem_name = ename;
              mem_ty = Hir.Ty_type;
              mem_vis = evis;
              mem_kind = Hir.Member_enum (eerror, evariants);
            }
      | Hir.Item_type_alias { tname; tvis; tty } ->
          Some
            {
              Hir.mem_name = tname;
              mem_ty = tty;
              mem_vis = tvis;
              mem_kind = Hir.Member_alias;
            }
      | Hir.Item_test _ | Hir.Item_pruned | Hir.Item_invalid -> None)
    items

(* Qualify bare nominal types belonging to [module_id] inside a type
   coming from that module. Types already qualified (imported by that
   module from elsewhere) and stdlib types are left alone. *)
let rec qualify_ty module_id type_names ty =
  let qualify = qualify_ty module_id type_names in
  match ty with
  | Hir.Ty_named [ name ] when List.mem name type_names ->
      Hir.Ty_named [ module_id; name ]
  | Hir.Ty_optional t -> Hir.Ty_optional (qualify t)
  | Hir.Ty_pointer t -> Hir.Ty_pointer (qualify t)
  | Hir.Ty_many_pointer t -> Hir.Ty_many_pointer (qualify t)
  | Hir.Ty_sentinel_pointer (s, t) -> Hir.Ty_sentinel_pointer (s, qualify t)
  | Hir.Ty_slice (t, c) -> Hir.Ty_slice (qualify t, c)
  | Hir.Ty_array (n, t) -> Hir.Ty_array (n, qualify t)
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
}

(* [user_modules] maps each import literal to the canonical path of the
   defining file and its exported members. Members are qualified by
   canonical path; declaration lists are derived from member kinds;
   comptime consts are seeded under ["alias.NAME"] keys, following
   re-export chains (["alias.reexport.NAME"]). *)
let process_imports ~user_modules ~import_aliases =
  let modules =
    List.map
      (fun (literal, canonical, same_package, members) ->
        let type_names =
          List.filter_map
            (fun (m : Hir.member) ->
              match m.Hir.mem_kind with
              | Hir.Member_struct _ | Hir.Member_enum _ | Hir.Member_alias ->
                  Some m.Hir.mem_name
              | Hir.Member_fn | Hir.Member_binding _ -> None)
            members
        in
        let members =
          List.map
            (fun (m : Hir.member) ->
              let mem_kind =
                match m.Hir.mem_kind with
                | Hir.Member_struct (fields, layout) ->
                    Hir.Member_struct
                      (qualify_fields canonical type_names fields, layout)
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
                | Hir.Member_fn | Hir.Member_binding _ | Hir.Member_alias ->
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
    List.concat_map
      (fun (literal, canonical, same_package, members) ->
        [ (literal, members); (canonical, members) ])
      modules
  in
  let module_ids =
    List.map (fun (literal, canonical, _, _) -> (literal, canonical)) modules
  in
  let imported_structs =
    List.concat_map
      (fun (_, canonical, _, members) ->
        List.filter_map
          (fun (m : Hir.member) ->
            match m.Hir.mem_kind with
            | Hir.Member_struct (fields, _) ->
                Some (imported_key canonical m.Hir.mem_name, fields)
            | _ -> None)
          members)
      modules
  in
  let struct_layouts =
    List.concat_map
      (fun (_, canonical, _, members) ->
        List.filter_map
          (fun (m : Hir.member) ->
            match m.Hir.mem_kind with
            | Hir.Member_struct (_, layout) ->
                Some (imported_key canonical m.Hir.mem_name, layout)
            | _ -> None)
          members)
      modules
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
            | _ -> None)
          members)
      modules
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
            | _ -> None)
          members)
      modules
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
          | Hir.Member_fn | Hir.Member_struct _ | Hir.Member_enum _
          | Hir.Member_alias ->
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
        modules;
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
  }
