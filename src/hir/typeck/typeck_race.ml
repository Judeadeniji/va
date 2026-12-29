open Typeck_state
module T = Typeck_types

(* Decision 0086. A value crosses a thread boundary in safe code only
   when every byte reachable from it is copied with no mutable storage
   behind it, immutable static data, transferred once under
   must-consume, or internally synchronized. Classification is
   structural; the exemption list names stdlib types whose internals
   are synchronized and whose thread-safety class lives in the type.
   The erased [mem.Allocator] does not cross: its class is not in the
   type. Function values cross only when captures are known: a named
   function, or a closure literal whose captures classify. *)

let fix =
  "Copy the data into the child, share it through a synchronized type, or wrap \
   the spawn in `unsafe { ... }` if you have arranged the synchronization \
   yourself"

let report ctx span what why =
  error ctx "E0514" span
    (what ^ " cannot cross to another thread in safe code, because " ^ why
   ^ ". " ^ fix)

let canonical ctx path =
  match T.resolve_named_path ctx path with Some p -> p | None -> path

let is_named ctx path names =
  let p = canonical ctx path in
  let rec suffix n = function
    | [] -> n = []
    | _ :: rest as whole -> whole = n || suffix n rest
  in
  List.exists (fun n -> suffix n p) names

(* Types exempt by name: internally synchronized, class in the type.
   [heap.Gpa] is locked; a frame [backdrop.Backdrop] may be read by
   scope children only (checked by the caller via [in_scope]). *)
let atomic_names =
  [
    [ "sync"; "AtomicBool" ];
    [ "sync"; "AtomicU8" ];
    [ "sync"; "AtomicU32" ];
    [ "sync"; "AtomicU64" ];
    [ "sync"; "AtomicUsize" ];
    [ "sync"; "AtomicI32" ];
    [ "sync"; "AtomicI64" ];
    [ "sync"; "AtomicIsize" ];
    [ "sync"; "AtomicPtr" ];
  ]

let exempt ctx ~in_scope path =
  is_named ctx path ([ "heap"; "Gpa" ] :: atomic_names)
  || (in_scope && is_named ctx path [ [ "backdrop"; "Backdrop" ] ])

let rec classify ctx ~in_scope ~seen ty : string option =
  (* [None] = may cross; [Some why] = first reason it may not. *)
  match ty with
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_literal _ | Hir.Ty_error | Hir.Ty_invalid | Hir.Ty_null
    ->
      None
  | Hir.Ty_str ->
      Some
        "a `str` view may point into mutable storage another thread writes \
         (only a string literal or module `const` may cross)"
  | Hir.Ty_pointer (Hir.Ty_named path)
    when in_scope && is_named ctx path atomic_names ->
      (* Sharing an atomic means sharing its address: [const shared =
         &counter] captured by scope children. The scope joins the
         children before [counter] can go away, and every access
         through the pointer is an atomic operation. Capturing the
         atomic value itself would copy it into a separate object. *)
      None
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ ->
      Some
        "it contains a raw pointer, and the pointed-to storage may be written \
         concurrently"
  | Hir.Ty_slice _ ->
      Some
        "it contains a slice, and a mutable alias of the same storage may be \
         written concurrently (a `[]const` view does not stop that)"
  | Hir.Ty_fn _ ->
      Some
        "a function type does not show what the function captures, so the \
         compiler cannot prove its captures are safe to share"
  | Hir.Ty_optional inner | Hir.Ty_range inner ->
      classify ctx ~in_scope ~seen inner
  | Hir.Ty_array (_, inner) -> classify ctx ~in_scope ~seen inner
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      List.find_map (classify ctx ~in_scope ~seen) members
  | Hir.Ty_record fields ->
      List.find_map
        (fun (name, fty, _) ->
          Option.map
            (fun why -> "field `" ^ name ^ "`: " ^ why)
            (classify ctx ~in_scope ~seen fty))
        fields
  | Hir.Ty_error_union (inner, _) -> classify ctx ~in_scope ~seen inner
  | Hir.Ty_join_handle inner -> classify ctx ~in_scope ~seen inner
  | Hir.Ty_module _ | Hir.Ty_type -> Some "it is not a runtime value"
  | Hir.Ty_named path -> (
      if exempt ctx ~in_scope path then None
      else if List.mem path seen then None
      else
        let seen = path :: seen in
        match T.struct_fields ctx path with
        | Some fields ->
            List.find_map
              (fun (f : Hir.field) ->
                Option.map
                  (fun why -> "field `" ^ f.fname ^ "`: " ^ why)
                  (classify ctx ~in_scope ~seen f.fty))
              fields
        | None -> (
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.find_map
                  (fun (v : Hir.variant) ->
                    List.find_map
                      (fun (f : Hir.field) ->
                        classify ctx ~in_scope ~seen f.fty)
                      v.vpayload)
                  variants
            | None -> (
                match
                  List.find_opt
                    (fun (n, _, _) -> [ n ] = path)
                    ctx.imported_aliases
                with
                | Some (_, target, _) -> classify ctx ~in_scope ~seen target
                | None -> (
                    match
                      List.assoc_opt (String.concat "." path)
                        (List.map
                           (fun (n, t, _) -> (n, t))
                           ctx.imported_aliases)
                    with
                    | Some target -> classify ctx ~in_scope ~seen target
                    | None -> (
                        match path with
                        | [ name ] -> (
                            match List.assoc_opt name ctx.decls.aliases with
                            | Some ast_ty ->
                                classify ctx ~in_scope ~seen
                                  (T.resolve_ty ctx ast_ty)
                            | None -> None)
                        | _ -> None)))))

let is_static_str ctx env (e : Hir.expr) =
  match e.Hir.edesc with
  | Hir.Expr_literal (Hir.Lit_string, _)
  | Hir.Expr_literal (Hir.Lit_raw_string, _)
  | Hir.Expr_literal (Hir.Lit_fenced_string, _) ->
      true
  | Hir.Expr_name [ name ] -> (
      match Name_res.lookup env name with
      | Some sym ->
          sym.Name_res.skind = Name_res.Module_binding
          && not sym.Name_res.smutable
      | None -> false)
  | _ -> false

let check_value ctx env ~in_scope what (e : Hir.expr) =
  if e.Hir.ety = Hir.Ty_str && is_static_str ctx env e then ()
  else
    match classify ctx ~in_scope ~seen:[] e.Hir.ety with
    | Some why -> report ctx e.Hir.espan what why
    | None -> ()

let check_capture ctx env ~in_scope (name, ty) span =
  let sym = Name_res.lookup env name in
  let mutable_binding =
    match sym with Some s -> s.Name_res.smutable | None -> false
  in
  let exempt_ty =
    match ty with Hir.Ty_named path -> exempt ctx ~in_scope path | _ -> false
  in
  if mutable_binding && not exempt_ty then
    report ctx span
      ("captured variable `" ^ name ^ "`")
      "it is a `var`, so this thread may write it while the child reads it. \
       Bind a `const` copy for the child, or share through a synchronized type"
  else if ty = Hir.Ty_str then
    match sym with
    | Some s
      when s.Name_res.skind = Name_res.Module_binding && not s.Name_res.smutable
      ->
        ()
    | _ ->
        report ctx span
          ("captured variable `" ^ name ^ "`")
          "a `str` view may point into mutable storage another thread writes \
           (only a string literal or module `const` may cross)"
  else
    match classify ctx ~in_scope ~seen:[] ty with
    | Some why -> report ctx span ("captured variable `" ^ name ^ "`") why
    | None -> ()

let is_named_fn ctx env (e : Hir.expr) =
  match e.Hir.edesc with
  | Hir.Expr_name [ name ] -> (
      match Name_res.lookup env name with
      | Some sym ->
          sym.Name_res.skind = Name_res.Module_fn
          || sym.Name_res.skind = Name_res.Extern_fn
      | None -> false)
  | Hir.Expr_name (head :: _ :: _) -> (
      match Name_res.lookup env head with
      | Some sym -> sym.Name_res.skind = Name_res.Import
      | None -> List.mem_assoc head ctx.import_aliases)
  | _ -> false

let check_spawn ctx env span args =
  if ctx.unsafe_depth > 0 then ()
  else
    let in_scope = ctx.thread_scope_depth > 0 in
    match args with
    | [] -> ()
    | f :: rest -> (
        (match f.Hir.edesc with
        | Hir.Expr_closure (_, _, captures, _) ->
            (* Unscoped capturing closures are already rejected by escape
               analysis; classification governs scope children. *)
            if in_scope then
              List.iter
                (fun cap -> check_capture ctx env ~in_scope cap f.Hir.espan)
                captures
        | _ ->
            if not (is_named_fn ctx env f) then
              report ctx f.Hir.espan "this function value"
                "a function type does not show what the function captures, so \
                 the compiler cannot prove its captures are safe to share. \
                 Spawn a named function or a closure literal, whose captures \
                 the compiler can check");
        List.iter
          (fun a -> check_value ctx env ~in_scope "this argument" a)
          rest;
        match f.Hir.ety with
        | Hir.Ty_fn fn_ty -> (
            match classify ctx ~in_scope:false ~seen:[] fn_ty.ret with
            | Some why -> report ctx span "the child's return value" why
            | None -> ())
        | _ -> ())

(* [thread.parallel_chunks]: input elements are shared read-only and
   output elements are written in disjoint chunks, so both element
   types must classify as crossable (an element containing a slice
   could alias storage outside its chunk). The worker follows the
   spawn function rule. *)
let check_parallel ctx env span (fn_ty : Hir.fn_ty) args =
  if ctx.unsafe_depth > 0 then ()
  else
    let slice_elems =
      List.filter_map
        (fun (_, ty, _) ->
          match ty with Hir.Ty_slice (elem, _) -> Some elem | _ -> None)
        fn_ty.Hir.params
    in
    List.iter
      (fun elem ->
        match classify ctx ~in_scope:true ~seen:[] elem with
        | Some why -> report ctx span "this parallel_chunks element type" why
        | None -> ())
      slice_elems;
    match List.rev args with
    | f :: _ -> (
        match f.Hir.edesc with
        | Hir.Expr_closure (_, _, captures, _) ->
            List.iter
              (fun cap -> check_capture ctx env ~in_scope:true cap f.Hir.espan)
              captures
        | _ ->
            if not (is_named_fn ctx env f) then
              report ctx f.Hir.espan "this worker function value"
                "a function type does not show what the function captures, so \
                 the compiler cannot prove its captures are safe to share. \
                 Pass a named function or a closure literal, whose captures \
                 the compiler can check")
    | [] -> ()
