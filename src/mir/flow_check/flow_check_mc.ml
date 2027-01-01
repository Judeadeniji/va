open Va_hir

(* #[must_consume(using = [...])] metadata in MIR flow checking.
   The hardcoded stdlib recognition in [Mir] stays as the equivalence
   backstop this gate; annotated types, user or stdlib, are enforced
   through the same obligation machinery. *)

type decl = Hir.must_consume_decl

let base_name name =
  match String.index_opt name '$' with
  | Some i -> String.sub name 0 i
  | None -> name

let decl_type_name (d : decl) =
  match List.rev d.mc_path with last :: _ -> last | [] -> ""

let decl_module (d : decl) =
  match d.mc_path with module_id :: _ -> module_id | [] -> ""

(* Two identities name the same defining module when they are equal,
   when both normalize to the same stdlib package path, or when one
   is a stdlib package and the other is a module inside it. *)
let same_module a b =
  a = b
  || Mir.normalize_stdlib_path [ a; "T" ] = Mir.normalize_stdlib_path [ b; "T" ]
  ||
  let pkg_of identity =
    match Mir.normalize_stdlib_path [ identity; "T" ] with
    | [ pkg; _ ] when Mir.identity_in_package pkg identity -> Some pkg
    | _ -> None
  in
  match (pkg_of a, pkg_of b) with Some p, Some q -> p = q | _ -> false

let is_stdlib_decl (d : decl) =
  let module_id = decl_module d in
  match Mir.normalize_stdlib_path [ module_id; decl_type_name d ] with
  | [ pkg; _ ] -> Mir.identity_in_package pkg module_id
  | _ -> false

(* The annotated declaration for a bare named type, following alias
   declarations to the original type. Generic instantiations carry
   the declaration base name before the [$] mangling. *)
let rec decl_of_ty mc decls module_name ty =
  match ty with
  | Hir.Ty_named [ name ] ->
      (* A bare named type is local to the module being checked. *)
      List.find_opt
        (fun (d : decl) ->
          decl_type_name d = base_name name
          && same_module (decl_module d) module_name)
        mc
  | Hir.Ty_named [ module_id; name ] -> (
      let found =
        List.find_opt
          (fun (d : decl) ->
            decl_type_name d = base_name name
            && same_module (decl_module d) module_id)
          mc
      in
      match found with
      | Some _ as hit -> hit
      | None -> (
          match Mir.decl_fields_reexport decls [ module_id; name ] with
          | Some [ target ] -> decl_of_ty mc decls module_name target
          | _ -> None))
  | _ -> None

let is_annotated_ty mc decls module_name ty =
  decl_of_ty mc decls module_name ty <> None

(* Obligation containment through aggregates and named declarations,
   cycle-guarded, mirroring [Mir.ty_contains] for the annotated
   predicate. A generic aggregate is must-consume exactly when its
   instantiated fields are. *)
let rec contains_annotated mc decls module_name seen ty =
  if is_annotated_ty mc decls module_name ty then true
  else
    match ty with
    | Hir.Ty_named path -> (
        if List.mem path seen then false
        else
          match Mir.decl_fields_reexport decls path with
          | Some tys ->
              List.exists
                (contains_annotated mc decls module_name (path :: seen))
                tys
          | None -> false)
    | Hir.Ty_optional t
    | Hir.Ty_array (_, t)
    | Hir.Ty_vec (t, _)
    | Hir.Ty_range t
    | Hir.Ty_error_union (t, _) ->
        contains_annotated mc decls module_name seen t
    | Hir.Ty_tuple ts | Hir.Ty_union ts ->
        List.exists (contains_annotated mc decls module_name seen) ts
    | Hir.Ty_record fields ->
        List.exists
          (fun (_, t, _) -> contains_annotated mc decls module_name seen t)
          fields
    | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
    | Hir.Ty_char | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
    | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _ | Hir.Ty_fn _ | Hir.Ty_error
    | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
    | Hir.Ty_type | Hir.Ty_invalid ->
        false

let contains_annotated_in mc decls module_name ty =
  contains_annotated mc decls module_name [] ty

let must_consume_in mc decls module_name ty =
  Mir.is_must_consume_ty_in decls ty
  || contains_annotated_in mc decls module_name ty

(* A user annotated type is a resource handle for storage purposes:
   retained optionals, pointer storage, and container formation keep
   the rejections [fs.File] and [process.Child] already have. Stdlib
   annotated types keep their existing storage rules this gate. *)
let contains_user_annotated mc decls module_name ty =
  let user_mc = List.filter (fun (d : decl) -> not (is_stdlib_decl d)) mc in
  contains_annotated_in user_mc decls module_name ty

let resource_like_in mc decls module_name ty =
  Mir.contains_resource_handle_ty_in decls ty
  || contains_user_annotated mc decls module_name ty

(* Nested must-consume fields of an annotated type: finishing the
   outer value never discharges these implicitly. *)
let has_nested_obligation mc decls module_name ty =
  match ty with
  | Hir.Ty_named path -> (
      match Mir.decl_fields_reexport decls path with
      | Some tys -> List.exists (must_consume_in mc decls module_name) tys
      | None -> false)
  | _ -> false

(* A bare annotated value with no nested obligation loads as a move,
   like a bare stdlib handle. One with nested fields loads as a
   container so partial extraction stays tracked. *)
let is_bare_annotated mc decls module_name ty =
  is_annotated_ty mc decls module_name ty
  && not (has_nested_obligation mc decls module_name ty)

(* Finisher signatures for a forgotten value: the annotated type
   itself, a contained annotated type, or the thread handle. *)
let rec finisher_sigs mc decls module_name seen ty =
  match decl_of_ty mc decls module_name ty with
  | Some d -> Some d.mc_finisher_sigs
  | None -> (
      match ty with
      | Hir.Ty_join_handle _ ->
          Some
            [
              "join(self: thread.JoinHandle(T)): T | thread.PanicError";
              "detach(self: thread.JoinHandle(T)): void";
            ]
      | Hir.Ty_named path ->
          if List.mem path seen then None
          else
            Option.bind (Mir.decl_fields_reexport decls path) (fun tys ->
                List.find_map
                  (finisher_sigs mc decls module_name (path :: seen))
                  tys)
      | Hir.Ty_optional t
      | Hir.Ty_array (_, t)
      | Hir.Ty_vec (t, _)
      | Hir.Ty_range t
      | Hir.Ty_error_union (t, _) ->
          finisher_sigs mc decls module_name seen t
      | Hir.Ty_tuple ts | Hir.Ty_union ts ->
          List.find_map (finisher_sigs mc decls module_name seen) ts
      | Hir.Ty_record fields ->
          List.find_map
            (fun (_, t, _) -> finisher_sigs mc decls module_name seen t)
            fields
      | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
      | Hir.Ty_char | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
      | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _ | Hir.Ty_fn _ | Hir.Ty_error
      | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
      | Hir.Ty_invalid ->
          None)

let finisher_sigs_of mc decls module_name ty =
  finisher_sigs mc decls module_name [] ty

(* Callee symbol shapes: [Owner$method], generic instantiation
   [Owner$method$hash$args], specialization [Owner$pattern_h<hash>$method],
   or a plain free-function name. *)
let parse_symbol symbol =
  match String.split_on_char '$' symbol with
  | [ name ] -> (None, name)
  | owner :: second :: rest ->
      if String.contains second '_' && rest <> [] then
        (Some owner, List.hd (List.rev rest))
      else (Some owner, second)
  | [] -> (None, symbol)

type call_class = Borrow | Finish | Transfer

(* Classify one argument of a call. Only a listed finisher finishes;
   an unlisted method on the type, defined in the type's defining
   module, borrows (trusted); everything else transfers. The receiver
   is the finisher's declared self index, or for a borrow the first
   argument of the annotated type. *)
let classify_call mc decls module_name path args arg_index arg_ty =
  let receiver_ty =
    match arg_ty with Hir.Ty_pointer inner -> inner | ty -> ty
  in
  match decl_of_ty mc decls module_name receiver_ty with
  | None -> Transfer
  | Some decl -> (
      let module_id, symbol =
        match path with
        | [ symbol ] -> (None, symbol)
        | identity :: rest -> (Some identity, String.concat "." rest)
        | [] -> (None, "")
      in
      let owner, method_name = parse_symbol symbol in
      let defining =
        match module_id with
        | Some identity -> same_module identity (decl_module decl)
        | None ->
            (* An unqualified callee is defined in the module being
               checked; it is the defining module only when the type
               is declared here, so a local orphan method transfers. *)
            same_module module_name (decl_module decl)
      in
      if not defining then Transfer
      else
        let owner_ok =
          match owner with
          | Some owner -> owner = decl_type_name decl
          | None -> true
        in
        if not owner_ok then Transfer
        else
          match
            List.find_index (fun f -> f = method_name) decl.mc_finishers
          with
          | Some i ->
              let self_index =
                Option.value (List.nth_opt decl.mc_self_indices i) ~default:0
              in
              if arg_index = self_index then Finish else Transfer
          | None -> (
              match List.assoc_opt method_name decl.mc_borrowers with
              | Some self_index ->
                  if arg_index = self_index then Borrow else Transfer
              | None ->
                  if owner = None then Transfer
                  else
                    let receiver_index =
                      List.find_index
                        (fun (arg : Mir.value) ->
                          let arg_ty =
                            match arg.Mir.vty with
                            | Hir.Ty_pointer inner -> inner
                            | ty -> ty
                          in
                          match decl_of_ty mc decls module_name arg_ty with
                          | Some d -> d.mc_path = decl.mc_path
                          | None -> false)
                        args
                    in
                    if receiver_index = Some arg_index then Borrow else Transfer
              ))

type entry_class = Entry_borrow | Entry_finish | Entry_normal

(* Classify the receiver parameter inside the function being checked.
   The function name is unqualified inside its defining module and
   module-qualified after merging; an orphan method on the type in
   another module is a transfer, never a borrow or a finisher. *)
let classify_entry mc decls module_name (fn : Mir.fn) param_ty =
  let receiver_ty =
    match param_ty with Hir.Ty_pointer inner -> inner | ty -> ty
  in
  match decl_of_ty mc decls module_name receiver_ty with
  | None -> Entry_normal
  | Some decl -> (
      let symbol =
        let name = fn.Mir.fname in
        match String.rindex_opt name '.' with
        | Some i ->
            (* Merged modules qualify the name with the defining
               module identity, which may be an implementation module
               inside the type's package. *)
            let identity = String.sub name 0 i in
            if same_module identity (decl_module decl) then
              Some (String.sub name (i + 1) (String.length name - i - 1))
            else None
        | None ->
            if same_module module_name (decl_module decl) then Some name
            else None
      in
      match symbol with
      | None -> Entry_normal
      | Some symbol ->
          let owner, method_name = parse_symbol symbol in
          let owner_ok =
            match owner with
            | Some owner -> owner = decl_type_name decl
            | None -> true
          in
          if not owner_ok then Entry_normal
          else if List.mem method_name decl.mc_finishers then Entry_finish
          else if List.mem_assoc method_name decl.mc_borrowers then Entry_borrow
          else if owner = None then Entry_normal
          else Entry_borrow)

(* An optional or error-union node wrapping a resource-like handle,
   retained in storage: extraction is the only step that creates a
   tracked obligation. *)
let is_retained_form mc decls module_name = function
  | Hir.Ty_optional inner | Hir.Ty_error_union (inner, _) ->
      resource_like_in mc decls module_name inner
  | _ -> false

let rec contains_retained_form mc decls module_name seen ty =
  if is_retained_form mc decls module_name ty then true
  else
    match ty with
    | Hir.Ty_named path -> (
        if List.mem path seen then false
        else
          match Mir.decl_fields_reexport decls path with
          | Some tys ->
              List.exists
                (contains_retained_form mc decls module_name (path :: seen))
                tys
          | None -> false)
    | Hir.Ty_optional t
    | Hir.Ty_array (_, t)
    | Hir.Ty_vec (t, _)
    | Hir.Ty_range t
    | Hir.Ty_error_union (t, _) ->
        contains_retained_form mc decls module_name seen t
    | Hir.Ty_tuple ts | Hir.Ty_union ts ->
        List.exists (contains_retained_form mc decls module_name seen) ts
    | Hir.Ty_record fields ->
        List.exists
          (fun (_, t, _) -> contains_retained_form mc decls module_name seen t)
          fields
    | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
    | Hir.Ty_char | Hir.Ty_str | Hir.Ty_pointer _ | Hir.Ty_many_pointer _
    | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _ | Hir.Ty_fn _ | Hir.Ty_error
    | Hir.Ty_join_handle _ | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _
    | Hir.Ty_type | Hir.Ty_invalid ->
        false

let contains_retained_form_in mc decls module_name ty =
  contains_retained_form mc decls module_name [] ty
