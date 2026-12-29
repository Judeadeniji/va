open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

(** Cross-module metadata for nominal type identity and comptime consts.

    The HIR member table an importer receives carries only (name, type,
    visibility) per member: it does not say which members are structs vs enums
    vs aliases, what layout a struct has, or what value a [pub comptime const]
    holds. Until that interface grows those fields, a module with any public
    item appends one synthetic private type-alias item whose name encodes that
    metadata. Importers read it from the member table, strip it, and use it to
    qualify imported nominal types by module and to seed cross-module comptime
    const values. The alias is never referenced by user code and emits no code.
*)

type metadata = {
  structs : (string * Hir.layout) list;
  enums : string list;
  aliases : string list;
  comptime : (string * Typeck_comptime.value * string option) list;
}

let empty_metadata = { structs = []; enums = []; aliases = []; comptime = [] }
let prefix = "\x00va-meta\x00"
let is_metadata_name name = String.starts_with ~prefix name

let hex_encode s =
  let buf = Buffer.create (String.length s * 2) in
  String.iter
    (fun c -> Buffer.add_string buf (Printf.sprintf "%02x" (Char.code c)))
    s;
  Buffer.contents buf

let hex_decode s =
  let n = String.length s in
  if n mod 2 <> 0 then None
  else
    let buf = Buffer.create (n / 2) in
    let rec go i =
      if i >= n then Some (Buffer.contents buf)
      else
        match int_of_string_opt ("0x" ^ String.sub s i 2) with
        | Some v ->
            Buffer.add_char buf (Char.chr v);
            go (i + 2)
        | None -> None
    in
    go 0

let encode_value = function
  | Typeck_comptime.VInt n -> Some ("i\x02" ^ Int64.to_string n)
  | Typeck_comptime.VFloat f -> Some ("f\x02" ^ Printf.sprintf "%.17g" f)
  | Typeck_comptime.VBool b -> Some ("b\x02" ^ string_of_bool b)
  | Typeck_comptime.VStr s -> Some ("s\x02" ^ hex_encode s)
  | Typeck_comptime.VArray _ | Typeck_comptime.VRecord _ -> None

let decode_value text =
  match String.split_on_char '\x02' text with
  | [ "i"; n ] ->
      Option.map (fun v -> Typeck_comptime.VInt v) (Int64.of_string_opt n)
  | [ "f"; f ] ->
      Option.map (fun v -> Typeck_comptime.VFloat v) (float_of_string_opt f)
  | [ "b"; "true" ] -> Some (Typeck_comptime.VBool true)
  | [ "b"; "false" ] -> Some (Typeck_comptime.VBool false)
  | [ "s"; hex ] ->
      Option.map (fun v -> Typeck_comptime.VStr v) (hex_decode hex)
  | _ -> None

let encode_layout (l : Hir.layout) =
  (if l.Hir.lpacked then "p" else "-")
  ^ (if l.Hir.lc then "c" else "-")
  ^ match l.Hir.lalign with Some a -> string_of_int a | None -> ""

let decode_layout text =
  if String.length text < 2 then
    { Hir.lpacked = false; lalign = None; lc = false }
  else
    {
      Hir.lpacked = text.[0] = 'p';
      lc = text.[1] = 'c';
      lalign =
        (if String.length text > 2 then
           int_of_string_opt (String.sub text 2 (String.length text - 2))
         else None);
    }

let encode_metadata (meta : metadata) =
  let section name entries =
    match entries with
    | [] -> []
    | _ -> [ name ^ "\x01" ^ String.concat "\x01" entries ]
  in
  prefix
  ^ String.concat "\x00"
      (section "structs"
         (List.map
            (fun (name, layout) -> name ^ "\x02" ^ encode_layout layout)
            meta.structs)
      @ section "enums" meta.enums
      @ section "aliases" meta.aliases
      @ section "comptime"
          (List.filter_map
             (fun (name, value, width) ->
               Option.map
                 (fun enc ->
                   name ^ "\x02" ^ Option.value width ~default:"" ^ "\x02" ^ enc)
                 (encode_value value))
             meta.comptime))

let decode_metadata name =
  if not (is_metadata_name name) then None
  else
    let body =
      String.sub name (String.length prefix)
        (String.length name - String.length prefix)
    in
    let sections = if body = "" then [] else String.split_on_char '\x00' body in
    let meta =
      List.fold_left
        (fun meta section ->
          match String.split_on_char '\x01' section with
          | "structs" :: entries ->
              {
                meta with
                structs =
                  List.map
                    (fun entry ->
                      match String.split_on_char '\x02' entry with
                      | [ name; layout ] -> (name, decode_layout layout)
                      | [ name ] ->
                          ( name,
                            { Hir.lpacked = false; lalign = None; lc = false }
                          )
                      | _ ->
                          ( entry,
                            { Hir.lpacked = false; lalign = None; lc = false }
                          ))
                    entries;
              }
          | "enums" :: entries -> { meta with enums = entries }
          | "aliases" :: entries -> { meta with aliases = entries }
          | "comptime" :: entries ->
              {
                meta with
                comptime =
                  List.filter_map
                    (fun entry ->
                      match String.split_on_char '\x02' entry with
                      | name :: width :: rest -> (
                          match decode_value (String.concat "\x02" rest) with
                          | Some value ->
                              Some
                                ( name,
                                  value,
                                  if width = "" then None else Some width )
                          | None -> None)
                      | _ -> None)
                    entries;
              }
          | _ -> meta)
        empty_metadata sections
    in
    Some meta

let is_public_item (item : Ast.item) =
  match item.idesc with
  | Ast.Item_fn f -> f.fvis <> Ast.Private
  | Ast.Item_struct s -> s.svis <> Ast.Private
  | Ast.Item_enum e -> e.evis <> Ast.Private
  | Ast.Item_type_alias a -> a.tvis <> Ast.Private
  | Ast.Item_binding b -> b.bvis <> Ast.Private
  | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid -> false

(* Synthetic metadata item for a module, or [None] when nothing is public
   (nothing can be imported from it, so no metadata is needed). *)
let metadata_item (file : Ast.file) comptime_consts const_widths =
  if not (List.exists is_public_item file.fitems) then None
  else
    let meta =
      List.fold_left
        (fun meta (item : Ast.item) ->
          match item.idesc with
          | Ast.Item_struct s ->
              {
                meta with
                structs =
                  meta.structs
                  @ [ (s.sname.name, Typeck_attrs.layout_of_attrs item.iattrs) ];
              }
          | Ast.Item_enum e ->
              { meta with enums = meta.enums @ [ e.ename.name ] }
          | Ast.Item_type_alias a ->
              { meta with aliases = meta.aliases @ [ a.tname.name ] }
          | Ast.Item_binding
              {
                bkind = Ast.Bind_comptime_const | Ast.Bind_const;
                bvis;
                bty;
                bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
                _;
              }
            when bvis <> Ast.Private -> (
              match List.assoc_opt id.name comptime_consts with
              | Some value ->
                  let width =
                    match List.assoc_opt id.name const_widths with
                    | Some _ as w -> w
                    | None -> Typeck_comptime_env.width_of_ast_ty bty
                  in
                  {
                    meta with
                    comptime = meta.comptime @ [ (id.name, value, width) ];
                  }
              | None -> meta)
          | Ast.Item_fn _ | Ast.Item_binding _ | Ast.Item_test _
          | Ast.Item_comptime _ | Ast.Item_invalid ->
              meta)
        empty_metadata file.fitems
    in
    Some
      {
        Hir.idesc =
          Hir.Item_type_alias
            {
              tname = encode_metadata meta;
              tvis = Hir.Private;
              tty = Hir.Ty_void;
            };
        ispan = Va_base.Span.dummy;
      }

(* Qualify bare nominal types belonging to [module_id] inside a type
   coming from that module, so [P] from module [a] becomes [a.P]. Types
   already qualified (imported by that module from elsewhere) and stdlib
   types are left alone. *)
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
  user_modules : (string * (string * Hir.ty * Hir.visibility) list) list;
  imported_structs : (string * Hir.field list) list;
  imported_enums : (string * bool * Hir.variant list * Hir.visibility) list;
  imported_aliases : (string * Hir.ty * Hir.visibility) list;
  struct_layouts : (string * Hir.layout) list;
  comptime_consts : (string * Typeck_comptime.value) list;
  comptime_widths : (string * string) list;
}

(* Rewrite everything an importer received so nominal types carry their
   defining module, and collect cross-module comptime const values keyed
   by the import alias used in this file (["a.N"]). Declaration lists are
   flat concatenations in import order; metadata counts say how many
   entries each module contributed. Leftover entries (transitive
   duplicates) keep bare keys and are found by name fallback. *)
let process_imports ~user_modules ~imported_structs ~imported_enums
    ~imported_aliases ~import_aliases =
  let modules =
    List.map
      (fun (literal, members) ->
        let meta =
          List.fold_left
            (fun acc (name, _, _) ->
              match decode_metadata name with
              | Some meta -> Some meta
              | None -> acc)
            None members
        in
        let members =
          List.filter (fun (name, _, _) -> not (is_metadata_name name)) members
        in
        (literal, T.normalize_module_id literal, members, meta))
      user_modules
  in
  let type_names_of members meta =
    match meta with
    | Some meta -> List.map fst meta.structs @ meta.enums @ meta.aliases
    | None ->
        List.filter_map
          (fun (name, ty, _) -> if ty = Hir.Ty_type then Some name else None)
          members
  in
  let user_modules =
    List.map
      (fun (literal, module_id, members, meta) ->
        let type_names = type_names_of members meta in
        ( literal,
          List.map
            (fun (name, ty, vis) ->
              (name, qualify_ty module_id type_names ty, vis))
            members ))
      modules
  in
  (* Consume declaration entries module by module. With metadata the
     count is exact; without it, consume while the head entry names a
     type of this module. *)
  let consume entries count names =
    let rec take n acc rest =
      if n <= 0 then (List.rev acc, rest)
      else
        match rest with
        | [] -> (List.rev acc, [])
        | entry :: rest -> take (n - 1) (entry :: acc) rest
    in
    match count with
    | Some n -> take n [] entries
    | None ->
        let rec greedy acc = function
          | ((name, _) as entry) :: rest when List.mem name names ->
              greedy (entry :: acc) rest
          | rest -> (List.rev acc, rest)
        in
        greedy [] entries
  in
  let imported_structs, struct_layouts =
    let rec go acc layouts entries = function
      | [] -> (List.rev acc @ entries, layouts)
      | (_, module_id, members, meta) :: rest ->
          let type_names = type_names_of members meta in
          let count =
            Option.map (fun (m : metadata) -> List.length m.structs) meta
          in
          let mine, entries = consume entries count type_names in
          let layouts =
            match meta with
            | Some meta ->
                List.map
                  (fun (name, layout) -> (imported_key module_id name, layout))
                  meta.structs
                @ layouts
            | None -> layouts
          in
          let mine =
            List.map
              (fun (name, fields) ->
                ( imported_key module_id name,
                  qualify_fields module_id type_names fields ))
              mine
          in
          go (List.rev_append mine acc) layouts entries rest
    in
    go [] [] imported_structs modules
  in
  let imported_enums =
    let entries =
      List.map
        (fun (name, is_error, variants, vis) ->
          (name, (is_error, variants, vis)))
        imported_enums
    in
    let rec go acc entries = function
      | [] -> List.rev acc @ entries
      | (_, module_id, members, meta) :: rest ->
          let type_names = type_names_of members meta in
          let count =
            Option.map (fun (m : metadata) -> List.length m.enums) meta
          in
          let mine, entries = consume entries count type_names in
          let mine =
            List.map
              (fun (name, (is_error, variants, vis)) ->
                ( imported_key module_id name,
                  ( is_error,
                    List.map
                      (fun (v : Hir.variant) ->
                        {
                          v with
                          Hir.vpayload =
                            qualify_fields module_id type_names v.Hir.vpayload;
                        })
                      variants,
                    vis ) ))
              mine
          in
          go (List.rev_append mine acc) entries rest
    in
    List.map
      (fun (name, (is_error, variants, vis)) -> (name, is_error, variants, vis))
      (go [] entries modules)
  in
  let imported_aliases =
    let entries =
      List.filter_map
        (fun (name, ty, vis) ->
          if is_metadata_name name then None else Some (name, (ty, vis)))
        imported_aliases
    in
    let rec go acc entries = function
      | [] -> List.rev acc @ entries
      | (_, module_id, members, meta) :: rest ->
          let type_names = type_names_of members meta in
          let count =
            Option.map (fun (m : metadata) -> List.length m.aliases) meta
          in
          let mine, entries = consume entries count type_names in
          let mine =
            List.map
              (fun (name, (ty, vis)) ->
                ( imported_key module_id name,
                  (qualify_ty module_id type_names ty, vis) ))
              mine
          in
          go (List.rev_append mine acc) entries rest
    in
    List.map (fun (name, (ty, vis)) -> (name, ty, vis)) (go [] entries modules)
  in
  let comptime_entries =
    List.concat_map
      (fun (alias, literal) ->
        match List.find_opt (fun (lit, _, _, _) -> lit = literal) modules with
        | Some (_, _, _, Some meta) ->
            List.map
              (fun (name, value, width) -> (alias ^ "." ^ name, value, width))
              meta.comptime
        | Some (_, _, _, None) | None -> [])
      import_aliases
  in
  let comptime_consts =
    List.map (fun (name, value, _) -> (name, value)) comptime_entries
  in
  let comptime_widths =
    List.filter_map
      (fun (name, _, width) -> Option.map (fun w -> (name, w)) width)
      comptime_entries
  in
  {
    user_modules;
    imported_structs;
    imported_enums;
    imported_aliases;
    struct_layouts;
    comptime_consts;
    comptime_widths;
  }
