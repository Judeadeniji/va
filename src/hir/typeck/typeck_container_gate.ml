open Typeck_generic_state
open Typeck_container_identity
open Typeck_container_drop
module Ast = Va_syntax.Ast

let template_is = Typeck_container_identity.template_is
let template_in_package = Typeck_container_identity.template_in_package
let container_kind = Typeck_container_identity.container_kind
let is_annotated_path = Typeck_container_identity.is_annotated_path

type formation = { pkg : string; name : string; arity : int }

(* The rejection for one formation argument, if any. Fixed storage
   has no teardown of its own, [OnceValue], [Frozen], and [View]
   copy their payload out on every read, and a map key is copied
   into hash and equality calls, so those positions reject every
   handle. Every other position rejects only what teardown cannot
   finish. *)
let formation_rejection st formation role arg =
  match formation.name with
  | "FixedList" | "FixedMap" -> (
      match find_handle st false arg with
      | Some handle -> Some { rhandle = handle; rreason = "fixed" }
      | None -> None)
  | "OnceValue" | "Frozen" | "View" -> (
      match find_handle st false arg with
      | Some handle -> Some { rhandle = handle; rreason = "copyout_payload" }
      | None -> None)
  | ("Map" | "Entry") when role = "key" -> (
      match find_handle st false arg with
      | Some handle -> Some { rhandle = handle; rreason = "key" }
      | None -> None)
  | _ -> find_undroppable st arg

let formation_of_template (t : template) : formation option =
  match (template_pkg t, t.tname) with
  | Some "collections", (("List" | "FixedList") as name) ->
      Some { pkg = "collections"; name; arity = 1 }
  | Some "collections", (("Map" | "FixedMap" | "Entry") as name) ->
      Some { pkg = "collections"; name; arity = 2 }
  | ( Some "sync",
      (("Mutex" | "RwLock" | "OnceValue" | "Frozen" | "View") as name) ) ->
      Some { pkg = "sync"; name; arity = 1 }
  | ( Some "sync",
      (("Channel" | "UnboundedChannel" | "Sender" | "Receiver" | "SendError") as
       name) ) ->
      Some { pkg = "sync"; name; arity = 1 }
  | _ -> None

(* Display a type as the user wrote it. A nested container formation
   reaches the gate as its mangled instantiation name; the
   instantiation registry carries the written form. *)
let rec display_ty st (ty : Ast.ty) =
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> (
      match
        List.find_opt (fun (name, _, _) -> name = id.name) st.instantiations
      with
      | Some (_, display, _) -> display
      | None -> pretty_ty st ty)
  | Ast.Ty_optional inner -> "?" ^ display_ty st inner
  | Ast.Ty_slice (is_const, inner) ->
      (if is_const then "[]const " else "[]") ^ display_ty st inner
  | Ast.Ty_tuple members ->
      "[" ^ String.concat ", " (List.map (display_ty st) members) ^ "]"
  | Ast.Ty_union members ->
      String.concat " | " (List.map (display_ty st) members)
  | Ast.Ty_applied (path, args) ->
      String.concat "." (List.map (fun i -> i.Ast.name) path)
      ^ "("
      ^ String.concat ", " (List.map (display_ty st) args)
      ^ ")"
  | _ -> pretty_ty st ty

let container_display st (t : template) formation args =
  let prefix =
    if String.contains t.tdisplay '.' then t.tdisplay
    else formation.pkg ^ "." ^ formation.name
  in
  prefix ^ "(" ^ String.concat ", " (List.map (display_ty st) args) ^ ")"

let message st (t : template) formation args role arg rejection meth =
  let handle = rejection.rhandle in
  let container = container_display st t formation args in
  let arg_display = display_ty st arg in
  let contains =
    if arg_display = handle.display then ""
    else "`" ^ arg_display ^ "` contains `" ^ handle.display ^ "`, and "
  in
  let named =
    "Keep each handle in its own named binding, or in a struct or tuple with a \
     named field for each handle, and finish each one explicitly"
  in
  let body =
    match rejection.rreason with
    | "owner" ->
        contains
        ^ "an allocator owner cannot be stored in a container: finishing it \
           needs its own `deinit` on the binding allocator views point at, and \
           container teardown cannot run that or preserve the pinning rule. \
           Keep the owner in its own named binding and finish it with `unsafe \
           { owner.deinit() }`"
    | "retained" ->
        contains
        ^ "a handle retained in an optional or error union cannot be a \
           container element: teardown cannot tell whether the handle is \
           present, so the obligation to finish each `" ^ handle.display
        ^ "` exactly once cannot be preserved. Store the handle itself as the \
           element, or keep it in its own named binding and finish it \
           explicitly"
    | "aggregate" ->
        contains
        ^ "an unannotated aggregate containing a handle cannot be a container \
           element: teardown finishes an element through its own finisher, and \
           this aggregate declares none, so the `" ^ handle.display
        ^ "` inside could be forgotten. Annotate the aggregate \
           `#[must_consume(using = [...])]` with a finisher that finishes the \
           handle, store the handle itself as the element, or keep it in its \
           own named binding"
    | "slice" ->
        contains
        ^ "a handle under a slice cannot be a container element: the slice \
           does not own its elements, so the obligation to finish each `"
        ^ handle.display
        ^ "` exactly once cannot be preserved. Store the handle itself as the \
           element instead"
    | "join_result" ->
        contains
        ^ "a join handle whose result holds a handle cannot be stored: \
           finishing a stored join handle detaches it, and the returned handle \
           would be discarded unfinished. Join it in a named binding and \
           finish the result explicitly"
    | "key" ->
        contains
        ^ "a must-consume handle cannot be a map key: hashing and equality \
           copy the key on every probe, so the obligation to finish each `"
        ^ handle.display
        ^ "` key exactly once cannot be preserved. Use a plain key and keep \
           the handle in the value, or in its own named binding"
    | "fixed" ->
        contains
        ^ "fixed storage cannot hold handles: it owns no storage and has no \
           teardown, and you keep a mutable alias of the buffer, so a handle \
           could be copied out of it, overwritten behind the container's back, \
           or left unfinished when the buffer is reused. Build an owning \
           container with an allocator instead, so teardown finishes every \
           element exactly once"
    | "copyout_payload" ->
        let noun =
          match formation.name with
          | "OnceValue" -> "the once value"
          | "Frozen" -> "the frozen value"
          | _ -> "the view"
        in
        contains ^ "the payload is copied out on every read, so " ^ noun
        ^ " cannot preserve the obligation to finish each `" ^ handle.display
        ^ "` exactly once. Keep the handle in its own named binding and finish \
           it explicitly, and share plain data through " ^ noun ^ " instead"
    | "copyout_op" ->
        contains ^ "`"
        ^ Option.value meth ~default:"get"
        ^ "` copies the element out while the container keeps it, so the same `"
        ^ handle.display
        ^ "` could be finished twice. Borrow the element place instead \
           (`at` on a list or map, `with` or `write` on a mutex or rwlock), \
           remove the element to take ownership of it (`pop`, `remove_at`, \
           `take`, or `replace`), or finish it through the container with \
           `clear`, `remove`, `set`, or `deinit`"
    | "finisher" ->
        contains
        ^ "teardown finishes an element through a finisher that takes only the \
           receiver, and `" ^ handle.display
        ^ "` declares none, so the container cannot finish it exactly once. \
           Keep it in its own named binding and finish it explicitly, or give \
           the type a receiver-only finisher"
    | _ ->
        contains
        ^ "the container cannot preserve the obligation to finish each `"
        ^ handle.display ^ "` " ^ role ^ " exactly once. " ^ named
  in
  "`" ^ container ^ "` is not supported yet: " ^ body

(* The span a diagnostic lands on: the formation or call as written,
   or, inside a generic instantiation, the outermost user call that
   caused the concrete instantiation. *)
let effective_span st span =
  match st.env with
  | None -> span
  | Some _ -> (
      match List.rev st.span_stack with
      | outermost :: _ -> outermost
      | [] -> span)

let env_is_stdlib st =
  match st.env with Some t -> template_pkg t <> None | None -> false

let report ?meth st (t : template) formation args span ~backstop =
  let roles =
    match formation.name with
    | "Map" | "FixedMap" | "Entry" -> [ "key"; "value" ]
    | "Mutex" | "RwLock" | "OnceValue" | "Frozen" | "View" -> [ "payload" ]
    | _ -> [ "element" ]
  in
  let span = effective_span st span in
  List.iteri
    (fun i arg ->
      if i < formation.arity && not (contains_unresolved st arg) then
        let role =
          match List.nth_opt roles i with Some r -> r | None -> "element"
        in
        let rejection =
          match meth with
          | Some _ when role <> "key" -> (
              (* Copy-out operations reject every handle element,
                 including the ones formation admits. A formation
                 rejection for the same argument is the same error,
                 reported once. *)
              match formation_rejection st formation role arg with
              | Some _ as rejection -> rejection
              | None -> (
                  match find_handle st false arg with
                  | Some handle ->
                      Some
                        {
                          rhandle = handle;
                          rreason = "copyout_op";
                        }
                  | None -> None))
          | _ -> formation_rejection st formation role arg
        in
        match rejection with
        | None -> ()
        | Some rejection ->
            let key =
              formation.pkg ^ "." ^ formation.name ^ "("
              ^ String.concat "$" (List.map encode_ty args)
              ^ "):" ^ role
              ^ Option.value ~default:"" (Option.map (fun m -> ":" ^ m) meth)
            in
            let args_key = String.concat "$" (List.map encode_ty args) in
            let already =
              List.exists (fun (k, _, _) -> k = key) st.reported_formations
            in
            let same_span =
              List.exists
                (fun (k, s, _) -> k = key && s = span)
                st.reported_formations
            in
            let constituent =
              (* A formation reached through a generic instantiation
                 that was already reported, whether written by the
                 user or reported at an earlier call, is the same
                 rejection. A formation inside a standard library
                 signature, such as [Entry(K, V)] inside
                 [FixedMap(K, V).on_buf] or [Sender(T)] inside
                 [Channel(T).init_page], is likewise the rejection
                 the operation or the written formation already
                 reported for these type arguments. *)
              (st.env <> None && already)
              || env_is_stdlib st
                 && List.exists
                      (fun (_, _, a) -> a = args_key)
                      st.reported_formations
            in
            if same_span || constituent || (backstop && already) then ()
            else (
              st.reported_formations <-
                (key, span, args_key) :: st.reported_formations;
              let diag =
                Va_base.Diagnostic.error ~code:"E0517" ~span
                  (message st t formation args role arg rejection meth)
              in
              if
                not
                  (List.exists
                     (fun (d : Va_base.Diagnostic.t) ->
                       d.code = diag.code && d.message = diag.message
                       && d.span = diag.span)
                     st.diags)
              then st.diags <- diag :: st.diags))
    args

(* Allocating heap storage for a resource handle is the formation
   half of heap slice and pointer storage: the allocation itself
   creates a place a handle can be retained where no tracked
   obligation exists. The store half is rejected in MIR flow
   checking. Only [fs.File] and [process.Child] count here; other
   must-consume handles keep their existing storage rules. *)
let alloc_formation_names =
  [
    "alloc_slice";
    "alloc_slice_init";
    "alloc_slice_uninit";
    "create";
    "create_init";
    "create_uninit";
  ]

let check_alloc_formation st (t : template) args span =
  if template_pkg t = Some "mem" && List.mem t.tname alloc_formation_names then
    match args with
    | arg :: _ when not (contains_unresolved st arg) -> (
        match
          match find_handle st false arg with
          | Some handle
            when handle.file_child || handle.noun = "allocator owner" ->
              Some handle
          | _ -> None
        with
        | Some handle ->
            let span = effective_span st span in
            let key = "mem." ^ t.tname ^ "(" ^ encode_ty arg ^ ")" in
            if
              not
                (List.exists (fun (k, _, _) -> k = key) st.reported_formations)
            then (
              st.reported_formations <-
                (key, span, encode_ty arg) :: st.reported_formations;
              let diag =
                Va_base.Diagnostic.error ~code:"E0518" ~span
                  ("allocating heap storage for `" ^ handle.display
                 ^ "` is not supported yet: heap slice or pointer storage \
                    cannot preserve the obligation to finish the handle \
                    exactly once, so it could be forgotten there or copied out \
                    and finished twice. Keep the handle in its own named \
                    binding and finish it explicitly")
              in
              if
                not
                  (List.exists
                     (fun (d : Va_base.Diagnostic.t) ->
                       d.code = diag.code && d.message = diag.message
                       && d.span = diag.span)
                     st.diags)
              then st.diags <- diag :: st.diags)
        | None -> ())
    | _ -> ()

let check_formation st (t : template) args span =
  check_alloc_formation st t args span;
  match formation_of_template t with
  | Some formation -> report st t formation args span ~backstop:false
  | None -> ()

(* Container and payload operations, by canonical defining module and
   owner. The type arguments of the operation template start with the
   container's own arguments; extra arguments, such as the result
   type of [Mutex.with], are not payload. Specialization
   constructors carry only the value argument: the key type is the
   one the specialization fixes. *)
let check_operation st (t : template) args span =
  check_alloc_formation st t args span;
  match String.split_on_char '$' t.tname with
  | [ owner; _method ] -> (
      let owner_template = { t with tname = owner } in
      match formation_of_template owner_template with
      | None -> ()
      | Some formation ->
          let args =
            match (formation.name, _method, args) with
            | ("FixedMap" | "Map"), "str_on_buf", [ v ]
            | ("FixedMap" | "Map"), "str_init", [ v ] ->
                [ ty_name "str" span; v ]
            | ("FixedMap" | "Map"), "int_on_buf", [ v ]
            | ("FixedMap" | "Map"), "int_init", [ v ] ->
                [ ty_name "i64" span; v ]
            | _ ->
                let rec take n = function
                  | [] -> []
                  | x :: rest -> if n <= 0 then [] else x :: take (n - 1) rest
                in
                take formation.arity args
          in
          if List.length args = formation.arity then
            (* Operations that copy an element out while the
               container keeps it, or append from a slice that does
               not own its elements, cannot preserve the obligation,
               even for the element types formation admits. *)
            let copyout =
              match (formation.name, _method) with
              | "List", ("get" | "view" | "append") -> true
              | "Map", ("get" | "entries") -> true
              | "Mutex", "get" -> true
              | "RwLock", ("get" | "read" | "try_read") -> true
              | _ -> false
            in
            if copyout then
              report ~meth:_method st owner_template formation args span
                ~backstop:true
            else report st owner_template formation args span ~backstop:true)
  | _ -> ()

let rec ast_of_hir_ty (ty : Hir.ty) : Ast.ty =
  let mk desc = { Ast.tdesc = desc; tspan = Va_base.Span.dummy } in
  match ty with
  | Hir.Ty_named path ->
      mk (Ast.Ty_name (List.map (fun n -> ident n Va_base.Span.dummy) path))
  | Hir.Ty_join_handle inner ->
      mk
        (Ast.Ty_applied
           ( [
               ident "thread" Va_base.Span.dummy;
               ident "JoinHandle" Va_base.Span.dummy;
             ],
             [ ast_of_hir_ty inner ] ))
  | Hir.Ty_optional inner -> mk (Ast.Ty_optional (ast_of_hir_ty inner))
  | Hir.Ty_pointer inner -> mk (Ast.Ty_pointer (ast_of_hir_ty inner))
  | Hir.Ty_many_pointer inner -> mk (Ast.Ty_many_pointer (ast_of_hir_ty inner))
  | Hir.Ty_sentinel_pointer (_, inner) ->
      mk (Ast.Ty_sentinel_pointer (None, ast_of_hir_ty inner))
  | Hir.Ty_slice (inner, is_const) ->
      mk (Ast.Ty_slice (is_const, ast_of_hir_ty inner))
  | Hir.Ty_array (_, inner) | Hir.Ty_vec (inner, _) | Hir.Ty_range inner ->
      mk (Ast.Ty_tuple [ ast_of_hir_ty inner ])
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      mk (Ast.Ty_tuple (List.map ast_of_hir_ty members))
  | Hir.Ty_record fields ->
      mk (Ast.Ty_tuple (List.map (fun (_, t, _) -> ast_of_hir_ty t) fields))
  | Hir.Ty_error_union (inner, _) -> ast_of_hir_ty inner
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      mk Ast.Ty_invalid
