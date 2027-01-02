open Va_hir

(* Field-place paths. A place is a root slot plus a dot path of
   field names from it ([""] is the root itself, ["h.b"] a nested
   field). Borrowing a place puts the obligation back exactly as
   it was; moving out of a place records the path as taken so a
   second take, or a whole-value use of a partially taken root,
   is rejected while sibling places stay available. *)
let path_join prefix field = if prefix = "" then field else prefix ^ "." ^ field

let path_ancestor a b =
  a = "" || a = b || String.starts_with ~prefix:(a ^ ".") b

let named_decl_fields decls path =
  let structs =
    List.filter_map
      (function
        | Mir.Decl_struct (name, fields, _, _) ->
            Some
              ( name,
                List.map
                  (fun (f : Hir.field) -> (f.Hir.fname, f.Hir.fty))
                  fields )
        | Mir.Decl_enum _ | Mir.Decl_alias _ -> None)
      decls
  in
  let exact =
    List.find_opt
      (fun (name, _) ->
        name = Mir.decl_key path || name = String.concat "." path)
      structs
  in
  match exact with
  | Some (_, fields) -> Some fields
  | None -> (
      (* Package-entry re-export or a bare local name: the unique
         declaration whose last identity segment is the type name,
         inside the named package when one is given. *)
      match List.rev path with
      | [] -> None
      | type_name :: rest -> (
          let pkg = match rest with [] -> None | _ -> Some (List.hd path) in
          let matches =
            List.filter
              (fun (name, _) ->
                match String.split_on_char '\x00' name with
                | [ prefix; decl_type ] -> (
                    decl_type = type_name
                    &&
                    match pkg with
                    | None -> true
                    | Some pkg ->
                        prefix = pkg
                        || String.starts_with ~prefix:(pkg ^ "/") prefix)
                | [ decl_type ] -> decl_type = type_name && pkg = None
                | _ -> false)
              structs
          in
          match matches with [ (_, fields) ] -> Some fields | _ -> None))

let named_alias_ty decls path =
  List.find_map
    (function
      | Mir.Decl_alias (name, ty)
        when name = Mir.decl_key path || name = String.concat "." path ->
          Some ty
      | Mir.Decl_struct _ | Mir.Decl_enum _ | Mir.Decl_alias _ -> None)
    decls

(* The must-consume leaf places of a type, by dot path. An
   annotated or hardcoded handle with no must-consume fields is
   its own leaf; an aggregate (annotated or not) whose fields
   carry the obligation has those fields as leaves, so finishing
   every leaf discharges the root and finishing one leaf of
   several does not. *)
let rec mc_leaves must_consume decls seen prefix ty =
  if not (must_consume ty) then []
  else
    match ty with
    | Hir.Ty_tuple elems ->
        List.concat_map
          (fun (i, elem) ->
            mc_leaves must_consume decls seen
              (path_join prefix (string_of_int i))
              elem)
          (List.mapi (fun i elem -> (i, elem)) elems)
    | Hir.Ty_record fields ->
        List.concat_map
          (fun (name, field_ty, _) ->
            mc_leaves must_consume decls seen (path_join prefix name) field_ty)
          fields
    | Hir.Ty_optional inner | Hir.Ty_error_union (inner, _) ->
        mc_leaves must_consume decls seen prefix inner
    | Hir.Ty_named path when not (List.mem path seen) -> (
        match named_alias_ty decls path with
        | Some target ->
            mc_leaves must_consume decls (path :: seen) prefix target
        | None -> (
            match named_decl_fields decls path with
            | Some fields ->
                let leaves =
                  List.concat_map
                    (fun (name, field_ty) ->
                      mc_leaves must_consume decls (path :: seen)
                        (path_join prefix name) field_ty)
                    fields
                in
                if leaves = [] then [ prefix ] else leaves
            | None -> [ prefix ]))
    | _ -> [ prefix ]
