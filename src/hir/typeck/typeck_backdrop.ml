open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

(* Type-based sink rules for the frame-bound [backdrop.Backdrop] view.
   A type that contains a view at any depth (nested structs and enum
   payloads, generic instantiations such as [List(Backdrop)] and
   [Map(K, A)], aliases and type-function results expanded before the
   check, tuples, optionals, unions, arrays, slices, and pointers to
   any of those) is itself frame-bound: it may live in a local, be
   passed down to a callee, be handed to a [thread.scope] child, and
   be the receiver of a method, but it may not be returned, stored in
   an aggregate, global, heap allocation, container, or channel,
   captured by a closure outside a scope, or sent to an unscoped
   spawn. The MIR escape pass enforces the general sinks on expanded
   types; this module gives the container, channel, and spawn call
   sites a diagnostic at the call instead of inside a generic
   instantiation. A function type does not contain a view: a
   [fn(bd: backdrop.Backdrop): bool] field is code that receives a
   view per call, which is how [io.Reader] stays storable. *)

let is_view_path ctx path =
  let canon =
    match T.resolve_named_path ctx path with Some p -> p | None -> path
  in
  canon = [ "backdrop"; "Backdrop" ]
  || (T.in_stdlib_package ctx "backdrop" && path = [ "Backdrop" ])
  ||
  (* Generic instantiations carry the defining module in a mangled
     segment ([.backdrop.<hash>.Backdrop]); the view identity is the
     same type. *)
  match List.rev path with
  | "Backdrop" :: rest ->
      List.exists
        (fun seg ->
          seg = "backdrop" || String.starts_with ~prefix:".backdrop." seg)
        rest
  | _ -> false

let alias_target ctx path =
  match
    List.find_opt
      (fun (n, _, _) ->
        [ n ] = path
        || n = String.concat "." path
        || n = String.concat "\x00" path)
      ctx.imported_aliases
  with
  | Some (_, target, _) -> Some target
  | None -> (
      match path with
      | [ name ] -> (
          match List.assoc_opt name ctx.decls.aliases with
          | Some ast_ty -> Some (T.resolve_ty ctx ast_ty)
          | None -> None)
      | _ -> None)

let rec contains ctx seen ty =
  match ty with
  | Hir.Ty_named path -> (
      if is_view_path ctx path then true
      else
        let canon =
          match T.resolve_named_path ctx path with Some p -> p | None -> path
        in
        if List.mem canon seen then false
        else
          let seen = canon :: seen in
          match T.struct_fields ctx path with
          | Some fields ->
              List.exists
                (fun (f : Hir.field) -> contains ctx seen f.fty)
                fields
          | None -> (
              match T.enum_variants ctx path with
              | Some (_, variants) ->
                  List.exists
                    (fun (v : Hir.variant) ->
                      List.exists
                        (fun (f : Hir.field) -> contains ctx seen f.fty)
                        v.vpayload)
                    variants
              | None -> (
                  match alias_target ctx path with
                  | Some target -> contains ctx seen target
                  | None -> false)))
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
      contains ctx seen inner
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      List.exists (contains ctx seen) members
  | Hir.Ty_record fields ->
      List.exists (fun (_, fty, _) -> contains ctx seen fty) fields
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let contains ctx ty = contains ctx [] ty

let fix =
  "Keep the view in this frame and pass it down to callees, or store and send \
   a `backdrop.OwnedBackdrop` and derive the view with `owned.backdrop()` \
   where it is used"

let report ctx span sink =
  error ctx "E0511" span
    ("a `backdrop.Backdrop` view is frame-bound and cannot be " ^ sink ^ ". "
   ^ fix)

(* Container and heap-allocation call sites whose storing instruction
   lives inside a generic instantiation: reject here, at the call,
   when any parameter or the result contains a view. Empty-container
   constructors are included: a container built to hold views has no
   lawful element to put in it, so building it is the sink. *)
let container_bases =
  [
    "List$init";
    "List$push";
    "List$append";
    "List$set";
    "List$pop";
    "List$get";
    "List$view";
    "FixedList$on_buf";
    "FixedList$push";
    "FixedList$append";
    "FixedList$set";
    "FixedList$pop";
    "FixedList$get";
    "FixedList$view";
    "FixedList$to_owned";
    "FixedString$to_owned";
    "Map$init";
    "Map$put";
    "Map$get";
    "Map$entries";
    "FixedMap$on_buf";
    "FixedMap$str_on_buf";
    "FixedMap$int_on_buf";
    "FixedMap$put";
    "FixedMap$get";
    "FixedMap$entries";
    "FixedMap$to_owned";
    "alloc_slice";
    "alloc_slice_init";
    "alloc_slice_uninit";
    "grow_slice";
    "resize_slice";
    "remap_slice";
    "copy";
    "set";
  ]

let in_stdlib_instantiation ctx =
  (* A generic instantiation of a standard library defining
     function (its name carries the defining module hash) may call
     container helpers internally; the outer call site in user code
     is where the sink is reported. A user generic wrapper keeps
     its own hash, so its container calls are still checked. *)
  let segments = String.split_on_char '$' ctx.current_item in
  (* Instantiation hashes digest the defining implementation
     module ([collections/src/list.va]), not the package entry. *)
  List.exists
    (fun hash ->
      List.exists
        (fun pkg -> T.package_hash_matches ctx pkg hash)
        [
          "backdrop";
          "collections";
          "fmt";
          "fs";
          "io";
          "math";
          "mem";
          "os";
          "process";
          "string";
          "sync";
          "testing";
          "thread";
          "time";
        ])
    segments

let check_container_call ctx span base (fn_ty : Hir.fn_ty) =
  if T.in_stdlib_package ctx "backdrop" || in_stdlib_instantiation ctx then ()
  else if List.mem base container_bases then
    let tys =
      fn_ty.Hir.ret :: List.map (fun (_, ty, _) -> ty) fn_ty.Hir.params
    in
    if List.exists (contains ctx) tys then
      report ctx span "stored in a container or heap allocation"

(* Container/heap defining functions reached as generic
   instantiations ([list_push$<collections hash>$...],
   [alloc_slice$<mem hash>$...]): the sink check runs at the call
   site so the diagnostic lands on user code, not inside the
   instantiation. *)
let check_container_name ctx span name fn_ty =
  match String.split_on_char '$' name with
  | owner :: method_name :: hash :: _
    when T.package_hash_matches ctx "collections" hash ->
      check_container_call ctx span (owner ^ "$" ^ method_name) fn_ty
  | base :: hash :: _ when T.package_hash_matches ctx "mem" hash ->
      check_container_call ctx span base fn_ty
  | _ -> ()

let check_container_callee ctx span (callee : Ast.expr) fn_ty =
  match callee.edesc with
  | Ast.Expr_name [ id ] -> check_container_name ctx span id.name fn_ty
  | _ -> ()
