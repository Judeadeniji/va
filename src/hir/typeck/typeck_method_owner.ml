open Typeck_state
module Ast = Va_syntax.Ast

(** Owner resolution for method definitions: which type an owner head names,
    where it is defined, and what an alias head denotes. *)

let primitives =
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
    "f16";
    "f32";
    "f64";
    "bool";
    "char";
    "str";
    "void";
    "never";
    "error";
  ]

type owner_kind =
  | KStruct
  | KEnum
  | KType_fn of int
  | KAlias of Ast.ty
  | KPrimitive
  | KUnion
  | KRecord
  | KFunction
  | KValue
  | KUnknown

type owner_info = {
  oid : string;
  okind : owner_kind;
  opackage : string option;
  ofields : (string * bool) list;
}

let is_type_ty (ty : Ast.ty) =
  match ty.tdesc with Ast.Ty_name [ id ] -> id.name = "type" | _ -> false

let ret_is_type (sig_ : Ast.fn_sig) =
  match sig_.ret with Some ty -> is_type_ty ty | None -> false

(* ---- owner resolution ---- *)

let local_type_fn items name =
  List.find_map
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_fn f when f.fname.name = name && f.fowner = None ->
          if ret_is_type f.fsig then Some (List.length f.fsig.params, f.fbody)
          else None
      | _ -> None)
    items

let local_fn items name =
  List.exists
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_fn f -> f.fname.name = name && f.fowner = None
      | _ -> false)
    items

let local_binding items name =
  List.find_map
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_binding b -> (
          match b.bpattern.pat_desc with
          | Ast.Pat_name id when id.name = name -> Some b
          | _ -> None)
      | _ -> None)
    items

(* [pub const Bytes = List(u8)] is a type alias in binding form. *)
let rec ty_of_expr (e : Ast.expr) : Ast.ty option =
  match e.edesc with
  | Ast.Expr_type ty -> Some ty
  | Ast.Expr_name path -> Some { Ast.tdesc = Ast.Ty_name path; tspan = e.espan }
  | Ast.Expr_field (recv, field) -> (
      match ty_of_expr recv with
      | Some { Ast.tdesc = Ast.Ty_name path; _ } ->
          Some { Ast.tdesc = Ast.Ty_name (path @ [ field ]); tspan = e.espan }
      | _ -> None)
  | Ast.Expr_call (callee, args) -> (
      let path =
        match callee.edesc with
        | Ast.Expr_name path -> Some path
        | Ast.Expr_field _ -> (
            match ty_of_expr callee with
            | Some { Ast.tdesc = Ast.Ty_name path; _ } -> Some path
            | _ -> None)
        | _ -> None
      in
      match path with
      | Some path ->
          let arg_tys =
            List.map (fun (a : Ast.arg) -> ty_of_expr a.arg_expr) args
          in
          if List.exists Option.is_none arg_tys then None
          else
            Some
              {
                Ast.tdesc = Ast.Ty_applied (path, List.filter_map Fun.id arg_tys);
                tspan = e.espan;
              }
      | None -> None)
  | _ -> None

let binding_alias_target items name =
  match local_binding items name with
  | Some b -> (
      match b.binit with
      | Some init -> (
          match init.edesc with
          | Ast.Expr_type _ | Ast.Expr_call _ -> ty_of_expr init
          | Ast.Expr_name [ id ]
            when local_type_fn items id.name <> None
                 || List.exists
                      (fun (item : Ast.item) ->
                        match item.idesc with
                        | Ast.Item_struct st -> st.sname.name = id.name
                        | Ast.Item_enum en -> en.ename.name = id.name
                        | Ast.Item_type_alias a -> a.tname.name = id.name
                        | _ -> false)
                      items ->
              ty_of_expr init
          | Ast.Expr_field _ -> ty_of_expr init
          | _ -> None)
      | None -> None)
  | None -> None

let struct_fields_of_ast (fields : Ast.field list) =
  List.map
    (fun (f : Ast.field) ->
      (f.fname.name, match f.fty.tdesc with Ast.Ty_fn _ -> true | _ -> false))
    fields

let hir_fields (fields : Hir.field list) =
  List.map
    (fun (f : Hir.field) ->
      (f.fname, match f.fty with Hir.Ty_fn _ -> true | _ -> false))
    fields

let type_fn_fields items name =
  match local_type_fn items name with
  | Some (_, body_opt) -> (
      match body_opt with
      | Some body ->
          List.find_map
            (fun (s : Ast.stmt) ->
              match s.sdesc with
              | Ast.Stmt_return
                  (Some { Ast.edesc = Ast.Expr_record (None, fields); _ }) ->
                  Some (List.map (fun (id, _) -> (id.Ast.name, false)) fields)
              | _ -> None)
            body.bstmts
          |> Option.value ~default:[]
      | None -> [])
  | None -> []

let package_display canonical =
  match String.split_on_char '/' canonical with
  | pkg :: _ :: _ when Typeck_types.is_stdlib_module pkg -> pkg
  | parts -> (
      match List.rev parts with
      | last :: parent :: _
        when last = "lib.va" || last = "main.va" || last = "index.va" ->
          parent
      | last :: _ ->
          if String.ends_with ~suffix:".va" last then
            String.sub last 0 (String.length last - 3)
          else last
      | [] -> canonical)

let same_package ctx canonical =
  canonical = ctx.module_name
  || List.mem canonical ctx.same_package_modules
  || Typeck_types.is_same_package ctx canonical
  ||
  match
    ( String.split_on_char '/' canonical,
      String.split_on_char '/' ctx.module_name )
  with
  | pkg :: _ :: _, pkg2 :: _ :: _ ->
      pkg = pkg2 && Typeck_types.is_stdlib_module pkg
  | _ -> false

let members_of_canonical ctx canonical =
  List.find_map
    (fun (key, members) ->
      let resolved =
        Option.value (List.assoc_opt key ctx.module_ids) ~default:key
      in
      if resolved = canonical || key = canonical then Some members else None)
    ctx.user_modules

let canonical_of_alias ctx alias =
  match List.assoc_opt alias ctx.import_aliases with
  | Some literal ->
      Some
        (Option.value (List.assoc_opt literal ctx.module_ids) ~default:literal)
  | None -> (
      match List.assoc_opt alias ctx.module_ids with
      | Some canonical -> Some canonical
      | None ->
          if List.mem_assoc alias ctx.user_modules then Some alias else None)

let rec owner_of_member ctx canonical (m : Hir.member) : owner_info =
  let oid = canonical ^ "\x00" ^ m.mem_name in
  let opackage =
    if same_package ctx canonical then None
    else Some (package_display canonical)
  in
  match m.mem_kind with
  | Hir.Member_struct (fields, _, _) ->
      { oid; okind = KStruct; opackage; ofields = hir_fields fields }
  | Hir.Member_enum _ -> { oid; okind = KEnum; opackage; ofields = [] }
  | Hir.Member_alias ->
      let target =
        Typeck_generic_imported.ast_of_hir_ty
          ~canonicals:(List.map fst ctx.user_modules)
          m.mem_ty
      in
      { oid; okind = KAlias target; opackage; ofields = [] }
  | Hir.Member_template (item, _) -> (
      match item.idesc with
      | Ast.Item_fn f when ret_is_type f.fsig ->
          {
            oid;
            okind = KType_fn (List.length f.fsig.params);
            opackage;
            ofields = [];
          }
      | _ -> { oid; okind = KFunction; opackage; ofields = [] })
  | Hir.Member_reexport { target_module; target_name } -> (
      match members_of_canonical ctx target_module with
      | Some members -> (
          match
            List.find_opt
              (fun (tm : Hir.member) -> tm.mem_name = target_name)
              members
          with
          | Some tm -> owner_of_member ctx target_module tm
          | None -> { oid; okind = KUnknown; opackage; ofields = [] })
      | None -> { oid; okind = KUnknown; opackage; ofields = [] })
  | Hir.Member_fn -> { oid; okind = KFunction; opackage; ofields = [] }
  | Hir.Member_binding _ -> { oid; okind = KValue; opackage; ofields = [] }

let resolve_owner ctx decls items (path : string list) : owner_info =
  let unknown =
    {
      oid = String.concat "." path;
      okind = KUnknown;
      opackage = None;
      ofields = [];
    }
  in
  match path with
  | [ name ] when List.mem name primitives ->
      {
        oid = "prim:" ^ name;
        okind = KPrimitive;
        opackage = None;
        ofields = [];
      }
  | [ name ] -> (
      match List.find_opt (fun (n, _, _) -> n = name) decls.structs with
      | Some (_, fields, _) ->
          {
            oid = ctx.module_name ^ "\x00" ^ name;
            okind = KStruct;
            opackage = None;
            ofields = hir_fields fields;
          }
      | None -> (
          match List.find_opt (fun (n, _, _, _) -> n = name) decls.enums with
          | Some _ ->
              {
                oid = ctx.module_name ^ "\x00" ^ name;
                okind = KEnum;
                opackage = None;
                ofields = [];
              }
          | None -> (
              match List.assoc_opt name decls.aliases with
              | Some target ->
                  {
                    oid = ctx.module_name ^ "\x00" ^ name;
                    okind = KAlias target;
                    opackage = None;
                    ofields = [];
                  }
              | None -> (
                  match local_type_fn items name with
                  | Some (arity, _) ->
                      {
                        oid = ctx.module_name ^ "\x00" ^ name;
                        okind = KType_fn arity;
                        opackage = None;
                        ofields = type_fn_fields items name;
                      }
                  | None -> (
                      match
                        List.find_opt
                          (fun lr -> lr.lr_name = name)
                          ctx.local_reexports
                      with
                      | Some lr -> owner_of_member ctx lr.lr_module lr.lr_member
                      | None -> (
                          if local_fn items name then
                            { unknown with okind = KFunction }
                          else if binding_alias_target items name <> None then
                            {
                              oid = ctx.module_name ^ "\x00" ^ name;
                              okind =
                                KAlias
                                  (Option.get (binding_alias_target items name));
                              opackage = None;
                              ofields = [];
                            }
                          else if local_binding items name <> None then
                            { unknown with okind = KValue }
                          else
                            (* Bare imported type through a package entry. *)
                            let imported =
                              List.find_map
                                (fun (canonical, members) ->
                                  let canonical =
                                    Option.value
                                      (List.assoc_opt canonical ctx.module_ids)
                                      ~default:canonical
                                  in
                                  match
                                    List.find_opt
                                      (fun (m : Hir.member) ->
                                        m.mem_name = name && m.mem_vis = Hir.Pub)
                                      members
                                  with
                                  | Some m -> Some (canonical, m)
                                  | None -> None)
                                ctx.user_modules
                            in
                            match imported with
                            | Some (canonical, m) ->
                                owner_of_member ctx canonical m
                            | None -> unknown))))))
  | alias :: rest -> (
      match canonical_of_alias ctx alias with
      | None -> unknown
      | Some canonical ->
          let rec walk canonical = function
            | [] -> unknown
            | [ name ] -> (
                match members_of_canonical ctx canonical with
                | Some members -> (
                    match
                      List.find_opt
                        (fun (m : Hir.member) -> m.mem_name = name)
                        members
                    with
                    | Some m -> owner_of_member ctx canonical m
                    | None -> unknown)
                | None -> unknown)
            | name :: more -> (
                match members_of_canonical ctx canonical with
                | Some members -> (
                    match
                      List.find_opt
                        (fun (m : Hir.member) -> m.mem_name = name)
                        members
                    with
                    | Some
                        {
                          Hir.mem_kind =
                            Hir.Member_binding { breexport = Some target; _ };
                          _;
                        } ->
                        walk target more
                    | Some
                        {
                          Hir.mem_kind =
                            Hir.Member_reexport { target_module; target_name };
                          _;
                        } ->
                        walk target_module (target_name :: more)
                    | _ -> unknown)
                | None -> unknown)
          in
          walk canonical rest)
  | [] -> unknown

(* Resolve an alias target to the identity and pattern it denotes.
   [Bytes2] for [Box(u8)] denotes pattern [Box(u8)] on base [Box]. *)
let rec alias_pattern ctx decls items seen (target : Ast.ty) :
    (string * Ast.ty) option =
  match target.tdesc with
  | Ast.Ty_applied (path, _) ->
      let info =
        resolve_owner ctx decls items (List.map (fun id -> id.Ast.name) path)
      in
      Some (info.oid, target)
  | Ast.Ty_name path -> (
      let names = List.map (fun id -> id.Ast.name) path in
      let info = resolve_owner ctx decls items names in
      match info.okind with
      | KAlias inner ->
          let key = String.concat "." names in
          if List.mem key seen then None
          else alias_pattern ctx decls items (key :: seen) inner
      | KUnion | KRecord -> None
      | _ -> Some (info.oid, target))
  | _ -> None

let alias_kind (target : Ast.ty) : owner_kind option =
  match target.tdesc with
  | Ast.Ty_union _ -> Some KUnion
  | Ast.Ty_record _ -> Some KRecord
  | _ -> None

let local_type_fn_arity items name = Option.map fst (local_type_fn items name)
let is_type_binding items name = binding_alias_target items name <> None
