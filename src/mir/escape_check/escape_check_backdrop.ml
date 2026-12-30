open Va_base
open Va_hir

(* Type-based sink rules for the frame-bound [backdrop.Backdrop]
   view, enforced on expanded MIR types. Containment is recursive:
   nested structs and enum payloads, generic instantiations
   ([List(Backdrop)], [Map(K, A)] where [A] contains a view),
   aliases and type-function results (both arrive as declarations
   whose fields are already substituted), tuples, optionals, unions,
   arrays, slices, and pointers to any of those. A type containing
   a view at any depth is itself frame-bound. A function type does
   not contain a view: it is code that receives one per call, which
   is how [io.Reader] stays storable. The defining [backdrop]
   module is exempt: it constructs views from the private node
   pointer. *)

let is_view_path path =
  path = [ "backdrop"; "Backdrop" ]
  ||
  match List.rev path with
  | "Backdrop" :: rest ->
      List.exists
        (fun seg ->
          seg = "backdrop" || String.starts_with ~prefix:".backdrop." seg)
        rest
  | _ -> false

let rec contains decls seen ty =
  match ty with
  | Hir.Ty_named path -> (
      if is_view_path path then true
      else if List.mem path seen then false
      else
        match Mir.decl_fields decls path with
        | Some tys -> List.exists (contains decls (path :: seen)) tys
        | None -> false)
  | Hir.Ty_optional inner
  | Hir.Ty_array (_, inner)
  | Hir.Ty_vec (inner, _)
  | Hir.Ty_range inner
  | Hir.Ty_pointer inner
  | Hir.Ty_many_pointer inner
  | Hir.Ty_sentinel_pointer (_, inner)
  | Hir.Ty_slice (inner, _)
  | Hir.Ty_join_handle inner
  | Hir.Ty_error_union (inner, _) ->
      contains decls seen inner
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      List.exists (contains decls seen) members
  | Hir.Ty_record fields ->
      List.exists (fun (_, fty, _) -> contains decls seen fty) fields
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let contains decls ty = contains decls [] ty

let diag span sink =
  Diagnostic.error ~code:"E0511" ~span
    ("a `backdrop.Backdrop` view is frame-bound and cannot be " ^ sink
   ^ ". Keep the view in this frame and pass it down to callees, or store and \
      send a `backdrop.OwnedBackdrop` and derive the view with \
      `owned.backdrop()` where it is used")

(* Enum variant constructors lower to a call to a synthesized
   constructor ([E.A(bd)]), not an aggregate instruction. *)
let is_variant_ctor decls path =
  match List.rev path with
  | variant :: (_ :: _ as rest) ->
      let enum_path = List.rev rest in
      let last = match rest with x :: _ -> x | [] -> "" in
      List.exists
        (function
          | Mir.Decl_enum (name, _, _, variants) ->
              (name = Mir.decl_key enum_path
              || name = last
              || String.ends_with ~suffix:("\x00" ^ last) name)
              && List.exists
                   (fun (v : Hir.variant) -> v.Hir.vname = variant)
                   variants
          | Mir.Decl_struct _ | Mir.Decl_alias _ -> false)
        decls
  | _ -> false
