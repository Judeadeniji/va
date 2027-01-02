open Typeck_generic_state
module Ast = Va_syntax.Ast

(* Canonical standard library identity: an entry module carries the
   package name itself, an implementation module under [src/] carries
   its file path. Both spellings, and the [.pkg.<hash>] segment form
   generic instantiations produce, name the same package. *)
let stdlib_pkgs =
  [
    "backdrop";
    "collections";
    "debug";
    "fmt";
    "fs";
    "io";
    "math";
    "mem";
    "os";
    "process";
    "string";
    "sync";
    "sys";
    "testing";
    "thread";
    "time";
  ]

let pkg_of_identity identity =
  let identity =
    if String.length identity > 0 && identity.[0] = '\x00' then
      String.sub identity 1 (String.length identity - 1)
    else identity
  in
  if List.mem identity stdlib_pkgs then Some identity
  else
    let segments = String.split_on_char '/' identity in
    let rec after_stdlib = function
      | "stdlib" :: pkg :: _ when List.mem pkg stdlib_pkgs -> Some pkg
      | _ :: rest -> after_stdlib rest
      | [] -> None
    in
    match segments with
    | pkg :: "src" :: _ :: _ when List.mem pkg stdlib_pkgs ->
        (* Canonical identity of an implementation module, nested
           ones included: [mem/src/heap/gpa.va] is [mem]. *)
        Some pkg
    | _ -> (
        match after_stdlib segments with
        | Some _ as pkg -> pkg
        | None -> (
            (* An implementation module reached through a standard library
               directory that is not spelled [stdlib] (for example a
               [VA_STDLIB_DIR] override): [collections/src/list.va] and
               [sync/lib.va] still name their package. *)
            match List.rev segments with
            | _file :: "src" :: pkg :: _ when List.mem pkg stdlib_pkgs ->
                Some pkg
            | ("lib.va" | "index.va") :: pkg :: _ when List.mem pkg stdlib_pkgs
              ->
                Some pkg
            | _ -> None))

let template_pkg (t : template) =
  match t.tmodule with
  | Some identity -> pkg_of_identity identity
  | None -> None

let template_is pkg name (t : template) =
  t.tname = name && template_pkg t = Some pkg

let template_in_package pkg (t : template) = template_pkg t = Some pkg

(* The module identity a written path prefix resolves to: an import
   alias, the defining template's import alias, an internal canonical
   segment, or the name as written when nothing resolves it. *)
let resolve_prefix st names =
  let take n xs =
    let rec go n = function
      | [] -> []
      | x :: rest -> if n <= 0 then [] else x :: go (n - 1) rest
    in
    go n xs
  in
  let alias_match =
    List.fold_left
      (fun best (prefix, canonical) ->
        let n = List.length prefix in
        if n > 0 && n < List.length names && take n names = prefix then
          match best with
          | Some (m, _) when m >= n -> best
          | _ -> Some (n, canonical)
        else best)
      None st.alias_paths
  in
  match alias_match with
  | Some (_, canonical) -> canonical
  | None -> (
      match names with
      | [] -> ""
      | first :: _ -> (
          let env_match =
            match st.env with
            | Some t -> List.assoc_opt first t.tenv_imports
            | None -> None
          in
          match env_match with
          | Some canonical -> canonical
          | None ->
              if String.length first > 0 && first.[0] = '\x00' then
                String.sub first 1 (String.length first - 1)
              else if String.starts_with ~prefix:"." first then
                (* [.fs.<hash>] mangled segment form. *)
                match String.split_on_char '.' first with
                | "" :: pkg :: _ -> pkg
                | _ -> first
              else if List.length names = 1 then
                match st.current_module with
                | Some canonical -> canonical
                | None -> first
              else first))

let path_pkg st names =
  let identity = resolve_prefix st names in
  match pkg_of_identity identity with
  | Some _ as pkg -> pkg
  | None ->
      (* Unresolved spelling: the written prefix itself is the only
         identity available, as in the MIR must-consume predicate. *)
      if List.mem identity stdlib_pkgs then Some identity else None

let last_name names = match List.rev names with x :: _ -> x | [] -> ""

let base_name name =
  match String.index_opt name '$' with
  | Some i -> String.sub name 0 i
  | None -> name

(* Member types of a named struct, enum, or alias declaration, by
   canonical identity first and bare name as the fallback the rest of
   the typechecker uses for declaration lookup. *)
let decl_members st names =
  let last = last_name names in
  let canonical = resolve_prefix st names in
  match List.assoc_opt (canonical ^ "\x00" ^ last) st.decl_tys with
  | Some _ as found -> found
  | None -> (
      match List.assoc_opt last st.decl_tys with
      | Some _ as found -> found
      | None ->
          List.find_map
            (fun (key, members) ->
              if String.ends_with ~suffix:("\x00" ^ last) key then Some members
              else None)
            st.decl_tys)

(* Annotated must-consume type named by a written path, resolved
   through import aliases to its defining module. *)
let is_annotated st names =
  let last = last_name names in
  let canonical = resolve_prefix st names in
  List.exists
    (fun (d : Hir.must_consume_decl) ->
      match d.mc_path with
      | [ decl_module; decl_name ] ->
          decl_name = base_name last
          && (decl_module = canonical
             || (match pkg_of_identity decl_module with
               | Some pkg ->
                   pkg = canonical || Some pkg = pkg_of_identity canonical
               | None -> false)
             || (List.length names = 1 && Some decl_module = st.current_module)
             )
      | _ -> false)
    st.must_consume_decls

let is_user_annotated st names =
  is_annotated st names
  && match path_pkg st names with Some _ -> false | None -> true

(* A generic instantiation reaches the gate under its mangled name
   ([List$<hash>]), which carries no module path: resolve it through
   the instantiation registry to its template and check the
   template against the annotated declarations. This is what makes
   [List(List(i32))] and [Map(i64, List(i32))] must-consume
   elements now that the owning containers are annotated. *)
let annotated_instantiation st last =
  match List.assoc_opt last st.struct_insts with
  | Some (key, args) -> (
      match template_of_key st key with
      | Some template
        when List.exists
               (fun (d : Hir.must_consume_decl) ->
                 match d.mc_path with
                 | [ decl_module; decl_name ] ->
                     decl_name = base_name template.tname
                     && (Some decl_module = template.tmodule
                        ||
                        match
                          ( pkg_of_identity decl_module,
                            Option.bind template.tmodule pkg_of_identity )
                        with
                        | Some a, Some b -> a = b
                        | _ -> false)
                 | _ -> false)
               st.must_consume_decls ->
          Some (template, args)
      | Some _ | None -> None)
  | None -> None

(* Owning versus fixed collections containers, by canonical
   identity: a user type named [List] is neither. The sync payload
   classification admits an owning container as a droppable
   must-consume payload and keeps fixed storage rejected, because
   fixed storage aliases a caller buffer. *)
let container_kind st names =
  let last = base_name (last_name names) in
  let owning = [ "List"; "Map"; "String"; "Bytes" ] in
  let fixed = [ "FixedList"; "FixedMap"; "FixedString"; "FixedBytes" ] in
  if path_pkg st names = Some "collections" then
    if List.mem last owning then Some `Owning
    else if List.mem last fixed then Some `Fixed
    else None
  else
    match annotated_instantiation st (last_name names) with
    | Some (template, _) when template_pkg template = Some "collections" ->
        let base = base_name template.tname in
        if List.mem base owning then Some `Owning
        else if List.mem base fixed then Some `Fixed
        else None
    | Some _ | None -> None

let is_annotated_path st names =
  is_annotated st names || annotated_instantiation st (last_name names) <> None
