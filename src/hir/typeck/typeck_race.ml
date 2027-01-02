open Typeck_state
module T = Typeck_types
module Ast = Va_syntax.Ast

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
   [mem.heap.Gpa] is locked; a frame [backdrop.Backdrop] may be read by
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

let sync_handle_bases =
  [
    "Mutex";
    "RwLock";
    "Frozen";
    "Sender";
    "Receiver";
    "BytesSender";
    "BytesReceiver";
    "Once";
    "OnceValue";
    "Semaphore";
    "WaitGroup";
    "Condvar";
  ]

let named_base path =
  match List.rev path with
  | last :: _ -> (
      match String.index_opt last '$' with
      | Some i -> String.sub last 0 i
      | None -> last)
  | [] -> ""

let is_sync_handle_path path =
  List.mem (named_base path) sync_handle_bases
  && (List.mem "sync" path || List.exists (fun n -> String.contains n '$') path)

(* #[synchronized] membership, validated at the declaration in the
   defining stdlib module and carried in member metadata: the race
   checker admits move/clone of members across threads. Membership
   is never inferred from shape. *)
let is_synchronized ctx path =
  List.mem path ctx.synchronized_types
  || List.mem (canonical ctx path) ctx.synchronized_types

let exempt ctx ~in_scope path =
  is_synchronized ctx path
  || is_named ctx path
       ([ [ "mem"; "Gpa" ]; [ "mem"; "ThreadSafeAllocator" ] ] @ atomic_names)
  || is_sync_handle_path (canonical ctx path)
  || (in_scope && is_named ctx path [ [ "backdrop"; "Backdrop" ] ])

(* Resource handles (an open file, a spawned child) cross threads
   by spawn argument and spawn capture: generated cleanup finishes
   every must-consume argument and capture exactly once when
   starting the child fails, so the obligation survives the move.
   They still do not cross by child return (a detached parent would
   strand the returned handle in the spawn state), parallel element
   or capture (workers share the value, so no single worker owns the
   obligation), or channel and payload storage (a queued handle can
   be discarded when a receiver closes, and one returned in a send
   error can be forgotten; that is container ownership, not spawn
   cleanup). A must-consume handle under a slice or pointer is
   rejected at every crossing, because cleanup is generated from
   the value layout and a slice or pointer does not own its
   elements. These classifications are explicit and fire inside
   [unsafe] too, like the backdrop sink rule, because [unsafe]
   asserts synchronization and cannot assert an obligation away. *)
let handle_names =
  [
    [ "fs"; "File" ];
    [ "fs"; "FileReader" ];
    [ "fs"; "FileWriter" ];
    [ "process"; "Child" ];
  ]

let owner_names =
  [
    [ "mem"; "Gpa" ];
    [ "mem"; "Fixed" ];
    [ "mem"; "Arena" ];
    [ "mem"; "DebugAllocator" ];
    [ "testing"; "FailingAllocator" ];
  ]

(* Allocator owners other than [mem.heap.Gpa] keep their state in the
   owner value and are not synchronized: they stay in one thread.
   [mem.heap.Gpa] may move once, and sharing goes through
   [mem.ThreadSafeAllocator] views while one thread keeps the
   owner and its deinit obligation. *)
let single_thread_owner_names =
  List.filter (fun name -> name <> [ "mem"; "Gpa" ]) owner_names

let owner_reason path =
  "it contains a `" ^ Hir_pp.path path
  ^ "` allocator owner, which is single-threaded: its state lives in the owner \
     value and allocator views point at that binding. Keep the owner in one \
     thread and send plain data, or share a `mem.heap.Gpa` through \
     `gpa.thread_safe_allocator()` views while one thread keeps the owner"

(* Must-consume recognition is the attribute metadata. Allocator
   owners stay named here until the pinning gate, because their
   single-thread classification is a pinning property, not only an
   obligation. *)
let is_must_consume_named ctx path =
  Typeck_must_consume.is_annotated_named ctx (canonical ctx path)
  || is_named ctx path owner_names

(* Types carried inside a named type: struct fields, enum payloads,
   or an alias target. *)
let named_inner_tys ctx path =
  match T.struct_fields ctx path with
  | Some fields -> Some (List.map (fun (f : Hir.field) -> f.fty) fields)
  | None -> (
      match T.enum_variants ctx path with
      | Some (_, variants) ->
          Some
            (List.concat_map
               (fun (v : Hir.variant) ->
                 List.map (fun (f : Hir.field) -> f.fty) v.vpayload)
               variants)
      | None -> (
          match
            List.find_opt (fun (n, _, _) -> [ n ] = path) ctx.imported_aliases
          with
          | Some (_, target, _) -> Some [ target ]
          | None -> (
              match path with
              | [ name ] -> (
                  match List.assoc_opt name ctx.decls.aliases with
                  | Some ast_ty -> Some [ T.resolve_ty ctx ast_ty ]
                  | None -> None)
              | _ -> None)))

type handle_kind = Resource | Must_consume

let rec contains_kind ctx kind ~seen ty =
  match ty with
  | Hir.Ty_named path -> (
      let named =
        match kind with
        | Resource ->
            is_named ctx path handle_names
            || Typeck_must_consume.is_annotated_named ctx (canonical ctx path)
               && not
                    (is_named ctx path
                       (owner_names
                       @ [
                           [ "backdrop"; "CancelSource" ];
                           [ "backdrop"; "OwnedBackdrop" ];
                         ])
                    || is_sync_handle_path (canonical ctx path))
        | Must_consume -> is_must_consume_named ctx path
      in
      named
      || (not (List.mem path seen))
         &&
         match named_inner_tys ctx path with
         | Some tys ->
             List.exists (contains_kind ctx kind ~seen:(path :: seen)) tys
         | None -> false)
  | Hir.Ty_join_handle inner ->
      kind = Must_consume || contains_kind ctx kind ~seen inner
  | Hir.Ty_optional inner
  | Hir.Ty_range inner
  | Hir.Ty_array (_, inner)
  | Hir.Ty_vec (inner, _)
  | Hir.Ty_error_union (inner, _)
  | Hir.Ty_slice (inner, _)
  | Hir.Ty_pointer inner
  | Hir.Ty_many_pointer inner
  | Hir.Ty_sentinel_pointer (_, inner) ->
      contains_kind ctx kind ~seen inner
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      List.exists (contains_kind ctx kind ~seen) members
  | Hir.Ty_record fields ->
      List.exists (fun (_, fty, _) -> contains_kind ctx kind ~seen fty) fields
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let contains_handle ctx ty = contains_kind ctx Resource ~seen:[] ty
let contains_must_consume ctx ty = contains_kind ctx Must_consume ~seen:[] ty

(* A must-consume handle under a slice or pointer: the crossing
   value does not own the elements, so generated cleanup cannot
   finish them exactly once. *)
let rec must_consume_in_unsupported ctx ~seen ty =
  match ty with
  | Hir.Ty_slice (elem, _)
  | Hir.Ty_pointer elem
  | Hir.Ty_many_pointer elem
  | Hir.Ty_sentinel_pointer (_, elem) ->
      contains_must_consume ctx elem
  | Hir.Ty_named path -> (
      (not (is_must_consume_named ctx path))
      && (not (List.mem path seen))
      &&
      match named_inner_tys ctx path with
      | Some tys ->
          List.exists (must_consume_in_unsupported ctx ~seen:(path :: seen)) tys
      | None -> false)
  | Hir.Ty_optional inner
  | Hir.Ty_range inner
  | Hir.Ty_array (_, inner)
  | Hir.Ty_vec (inner, _)
  | Hir.Ty_error_union (inner, _) ->
      must_consume_in_unsupported ctx ~seen inner
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      List.exists (must_consume_in_unsupported ctx ~seen) members
  | Hir.Ty_record fields ->
      List.exists
        (fun (_, fty, _) -> must_consume_in_unsupported ctx ~seen fty)
        fields
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_fn _ | Hir.Ty_error | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      false

let unsupported_reason =
  "it contains a must-consume handle inside a slice or behind a pointer,    \
   and that storage does not own the handle, so the compiler cannot finish    \
   it exactly once if starting the child fails. Pass or capture the handle    \
   itself, or a struct or tuple holding it in a named field"

let return_reason =
  "it is or contains an `fs.File`, `fs.FileReader`, `fs.FileWriter`, or    \
   `process.Child` handle, and a handle cannot be returned from a spawned    \
   child yet: a parent that detaches instead of joining would strand the    \
   returned handle unfinished. Open the file or spawn the process in the    \
   parent, or pass the handle into the child as a spawn argument or capture"

let parallel_reason =
  "it is or contains an `fs.File`, `fs.FileReader`, `fs.FileWriter`, or    \
   `process.Child` handle, and a handle cannot cross into    \
   `thread.parallel_chunks` yet: the workers share the value, so no single    \
   worker owns the obligation to finish it exactly once. Keep the handle    \
   outside the parallel section and finish it there, or give each worker    \
   plain data"

let payload_reason =
  "it is or contains an `fs.File`, `fs.FileReader`, `fs.FileWriter`, or    \
   `process.Child` handle, and a handle cannot be stored in a channel or    \
   synchronization payload yet: a queued handle can be discarded when a    \
   receiver closes, and one returned in a send error can be forgotten, so    \
   the obligation to finish it exactly once cannot be preserved. Send plain    \
   data and open the file or spawn the process on the receiving side, or    \
   move the handle into a spawned child as an argument or capture"

let report_handle ctx span what reason =
  error ctx "E0518" span
    (what ^ " cannot move to another thread, because " ^ reason)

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
  | Hir.Ty_vec (inner, _) -> classify ctx ~in_scope ~seen inner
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
      if is_named ctx path single_thread_owner_names then
        Some (owner_reason (canonical ctx path))
      else if
        (* Resource handles classify by their fields: the descriptor is
         a plain integer, and the obligation moves with the value.
         Routes that cannot preserve the obligation reject the handle
         before classification. *)
        exempt ctx ~in_scope path
      then None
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

(* [handles] is [Some reason] when this route cannot preserve a
   resource handle obligation (parallel workers), [None] when
   generated spawn cleanup preserves it. *)
let check_value ctx env ~in_scope ~handles what (e : Hir.expr) =
  if must_consume_in_unsupported ctx ~seen:[] e.Hir.ety then
    report_handle ctx e.Hir.espan what unsupported_reason
  else if
    match handles with Some _ -> contains_handle ctx e.Hir.ety | None -> false
  then report_handle ctx e.Hir.espan what (Option.get handles)
  else if (not in_scope) && Typeck_backdrop.contains ctx e.Hir.ety then
    Typeck_backdrop.report ctx e.Hir.espan
      "passed to an unscoped `thread.spawn`"
  else if ctx.unsafe_depth > 0 then ()
  else if e.Hir.ety = Hir.Ty_str && is_static_str ctx env e then ()
  else
    match classify ctx ~in_scope ~seen:[] e.Hir.ety with
    | Some why -> report ctx e.Hir.espan what why
    | None -> ()

let check_capture ctx env ~in_scope ~handles (name, ty) span =
  let sym = Name_res.lookup env name in
  let mutable_binding =
    match sym with Some s -> s.Name_res.smutable | None -> false
  in
  let exempt_ty =
    match ty with Hir.Ty_named path -> exempt ctx ~in_scope path | _ -> false
  in
  if must_consume_in_unsupported ctx ~seen:[] ty then
    report_handle ctx span
      ("captured variable `" ^ name ^ "`")
      unsupported_reason
  else if match handles with Some _ -> contains_handle ctx ty | None -> false
  then
    report_handle ctx span
      ("captured variable `" ^ name ^ "`")
      (Option.get handles)
  else if (not in_scope) && Typeck_backdrop.contains ctx ty then
    Typeck_backdrop.report ctx span
      "captured by a closure handed to an unscoped `thread.spawn`"
  else if ctx.unsafe_depth > 0 then ()
  else if
    mutable_binding && (not exempt_ty) && not (contains_must_consume ctx ty)
    (* Capturing a must-consume value moves it: the binding is dead
       after the capture, so a [var] handle cannot be written by
       this thread while the child holds it. *)
  then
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
  (* The backdrop sink rule applies even inside [unsafe]: a view
     crossing to an unscoped child is rejected by type, and the fix
     is an owned handle, not an unsafe assertion. Other race checks
     stay no-ops inside [unsafe]. *)
  let in_scope = ctx.thread_scope_depth > 0 in
  match args with
  | [] -> ()
  | f :: rest -> (
      (match f.Hir.edesc with
      | Hir.Expr_closure (_, _, captures, _) ->
          (* Captures classify in both forms: scope children borrow
               the frame, unscoped children receive a moved copy of
               the capture environment (escape analysis admits only
               move-crossable captures there). A backdrop view is
               admitted in scope only. *)
          List.iter
            (fun cap ->
              check_capture ctx env ~in_scope ~handles:None cap f.Hir.espan)
            captures
      | _ ->
          if ctx.unsafe_depth = 0 && not (is_named_fn ctx env f) then
            report ctx f.Hir.espan "this function value"
              "a function type does not show what the function captures, so \
               the compiler cannot prove its captures are safe to share. Spawn \
               a named function or a closure literal, whose captures the \
               compiler can check");
      List.iter
        (fun a -> check_value ctx env ~in_scope ~handles:None "this argument" a)
        rest;
      match f.Hir.ety with
      | Hir.Ty_fn fn_ty -> (
          if contains_handle ctx fn_ty.ret then
            report_handle ctx span "the child's return value" return_reason
          else if Typeck_backdrop.contains ctx fn_ty.ret then
            Typeck_backdrop.report ctx span "returned from a spawned child"
          else if ctx.unsafe_depth = 0 then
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
  let slice_elems_all =
    List.filter_map
      (fun (_, ty, _) ->
        match ty with Hir.Ty_slice (elem, _) -> Some elem | _ -> None)
      fn_ty.Hir.params
  in
  List.iter
    (fun elem ->
      if contains_handle ctx elem then
        report_handle ctx span "this parallel_chunks element type"
          parallel_reason)
    slice_elems_all;
  if ctx.unsafe_depth > 0 then
    (* Handle and unknown-capture rules fire inside [unsafe] too;
       the race classification below does not. *)
    match List.rev args with
    | f :: _ -> (
        match f.Hir.edesc with
        | Hir.Expr_closure (_, _, captures, _) ->
            List.iter
              (fun cap ->
                check_capture ctx env ~in_scope:true
                  ~handles:(Some parallel_reason) cap f.Hir.espan)
              captures
        | _ ->
            if not (is_named_fn ctx env f) then
              report_handle ctx f.Hir.espan "this worker function value"
                "its captures are not visible here, so a must-consume handle \
                 it captured would be shared by every worker with nobody \
                 owning the obligation to finish it. Pass a named function or \
                 a closure literal, whose captures the compiler can see")
    | [] -> ()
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
              (fun cap ->
                check_capture ctx env ~in_scope:true
                  ~handles:(Some parallel_reason) cap f.Hir.espan)
              captures
        | _ ->
            if not (is_named_fn ctx env f) then
              report ctx f.Hir.espan "this worker function value"
                "a function type does not show what the function captures, so \
                 the compiler cannot prove its captures are safe to share. \
                 Pass a named function or a closure literal, whose captures \
                 the compiler can check")
    | [] -> ()

(* Payload classes (decision 0088 section 2): crossable copied by
   value, transferable moved once, deep-copyable for Frozen. *)
type payload_kind = Crossable | Transferable | Deep_copyable

let rec payload_classify ctx kind ~seen ty : string option =
  let bad why = Some why in
  match ty with
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_literal _ | Hir.Ty_error | Hir.Ty_invalid | Hir.Ty_null
    ->
      None
  | Hir.Ty_str -> (
      match kind with
      | Deep_copyable -> None
      | Crossable | Transferable ->
          bad "it contains a `str` view into possibly mutable storage")
  | Hir.Ty_slice (elem, _) -> (
      match kind with
      | Deep_copyable -> payload_classify ctx kind ~seen elem
      | Crossable | Transferable ->
          bad "it contains a slice, which aliases storage outside the primitive"
      )
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ ->
      bad "it contains a raw pointer"
  | Hir.Ty_fn _ ->
      bad "it contains a function value, whose captures are not visible"
  | Hir.Ty_optional inner | Hir.Ty_range inner ->
      payload_classify ctx kind ~seen inner
  | Hir.Ty_array (_, inner) -> payload_classify ctx kind ~seen inner
  | Hir.Ty_vec (inner, _) -> payload_classify ctx kind ~seen inner
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      List.find_map (payload_classify ctx kind ~seen) members
  | Hir.Ty_record fields ->
      List.find_map
        (fun (name, fty, _) ->
          Option.map
            (fun why -> "field `" ^ name ^ "`: " ^ why)
            (payload_classify ctx kind ~seen fty))
        fields
  | Hir.Ty_error_union (inner, _) -> payload_classify ctx kind ~seen inner
  | Hir.Ty_join_handle inner -> (
      match kind with
      | Transferable -> payload_classify ctx Transferable ~seen inner
      | Crossable | Deep_copyable -> bad "it contains a join handle")
  | Hir.Ty_module _ | Hir.Ty_type -> bad "it is not a runtime value"
  | Hir.Ty_named path -> (
      let path = canonical ctx path in
      let base = named_base path in
      let collections_container =
        List.mem "collections" path
        || List.exists
             (fun seg ->
               match String.split_on_char '$' seg with
               | _ :: hash :: _ -> T.package_hash_matches ctx "collections" hash
               | _ -> false)
             path
      in
      if
        collections_container
        && List.mem base
             [ "FixedList"; "FixedMap"; "FixedString"; "FixedBytes" ]
      then
        bad
          "it contains a fixed-storage container, which aliases a caller \
           buffer; use the owning container, whose teardown finishes its \
           elements exactly once"
      else if
        collections_container
        && List.mem base [ "List"; "Map"; "String"; "Bytes" ]
      then
        match kind with
        | Deep_copyable ->
            bad
              "it contains an owning container, which cannot be copied out of \
               this primitive without aliasing its storage"
        | Crossable | Transferable -> None
      else if is_sync_handle_path path then
        match kind with
        | Transferable -> None
        | Crossable | Deep_copyable -> bad "it contains a sync handle"
      else if is_synchronized ctx path then
        match kind with
        | Transferable -> None
        | Crossable | Deep_copyable ->
            bad
              ("it contains a synchronized handle (`" ^ String.concat "." path
             ^ "`), which moves once and cannot be copied into a payload")
      else if is_named ctx path single_thread_owner_names then
        bad (owner_reason path)
      else if is_named ctx path handle_names then
        match kind with
        | Deep_copyable -> bad payload_reason
        | Crossable | Transferable -> None
      else if is_named ctx path [ [ "backdrop"; "Backdrop" ] ] then
        bad
          "it contains a Backdrop view, which is frame-bound and cannot be \
           stored in a channel or payload; send an OwnedBackdrop and derive \
           the view per call"
      else if
        is_named ctx path
          [ [ "mem"; "Allocator" ]; [ "io"; "Reader" ]; [ "io"; "Writer" ] ]
      then bad "it contains an erased allocator or reader/writer"
      else if
        is_named ctx path
          ([ [ "mem"; "Gpa" ]; [ "mem"; "ThreadSafeAllocator" ] ] @ atomic_names)
      then
        match kind with
        | Deep_copyable -> bad "it contains an allocator or atomic"
        | Crossable | Transferable -> None
      else if
        Typeck_must_consume.is_annotated_named ctx path
        && not (is_named ctx path owner_names)
      then
        (* An annotated handle owns its fields through its finisher.
           It moves into the payload once and payload teardown, a
           queued discard, or a send-error return finishes or
           returns it exactly once. Copy-out payloads are rejected
           by the container gate before this classification. *)
        match kind with
        | Deep_copyable ->
            bad
              "it contains a must-consume handle, which cannot be copied out \
               of this primitive"
        | Crossable | Transferable -> None
      else if List.mem path seen then None
      else
        let seen = path :: seen in
        match T.struct_fields ctx path with
        | Some fields ->
            List.find_map
              (fun (f : Hir.field) ->
                Option.map
                  (fun why -> "field `" ^ f.fname ^ "`: " ^ why)
                  (payload_classify ctx kind ~seen f.fty))
              fields
        | None -> (
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.find_map
                  (fun (v : Hir.variant) ->
                    List.find_map
                      (fun (f : Hir.field) ->
                        Option.map
                          (fun why -> "field `" ^ f.fname ^ "`: " ^ why)
                          (payload_classify ctx kind ~seen f.fty))
                      v.vpayload)
                  variants
            | None -> (
                match
                  List.find_opt
                    (fun (n, _, _) -> [ n ] = path)
                    ctx.imported_aliases
                with
                | Some (_, target, _) -> payload_classify ctx kind ~seen target
                | None -> None)))

let sync_error ctx span msg = error ctx "E0515" span msg

let check_payload ctx span what kind ty =
  if must_consume_in_unsupported ctx ~seen:[] ty then
    report_handle ctx span what unsupported_reason
  else if kind = Deep_copyable && contains_handle ctx ty then
    report_handle ctx span what payload_reason
  else if Typeck_backdrop.contains ctx ty then
    Typeck_backdrop.report ctx span
      "stored in a channel or synchronization payload"
  else if ctx.unsafe_depth > 0 then ()
  else
    match payload_classify ctx kind ~seen:[] ty with
    | Some why ->
        sync_error ctx span
          (what ^ " is not allowed here, because " ^ why
         ^ ". Copy plain data in, or restructure so no mutable storage is \
            reachable from the value")
    | None -> ()

(* [base] is the sync defining-function base name ([mutex_with],
   [sender_send], [once_call], ...); [args] are the checked value
   arguments including the receiver. *)
let check_sync ctx env span base (fn_ty : Hir.fn_ty) args =
  (* Payload backdrop sinks are checked even inside [unsafe], like
     the spawn sink; other payload and callback checks are safe-code
     only. *)
  if true then (
    let arg_ty i =
      match List.nth_opt args i with Some e -> Some e.Hir.ety | None -> None
    in
    let callback_bases =
      [
        "Mutex$with";
        "Mutex$try_with";
        "Mutex$wait_until";
        "RwLock$read";
        "RwLock$try_read";
        "RwLock$write";
        "RwLock$try_write";
        "Frozen$read";
        "Once$call";
        "OnceValue$get_or_init";
      ]
    in
    (match base with
    | "Mutex$init" | "RwLock$init" ->
        Option.iter
          (check_payload ctx span "this Mutex/RwLock payload" Crossable)
          (arg_ty 1)
    | "Mutex$init_page" | "RwLock$init_page" ->
        Option.iter
          (check_payload ctx span "this Mutex/RwLock payload" Crossable)
          (arg_ty 0)
    | "Mutex$set" | "Mutex$replace" | "RwLock$set" ->
        Option.iter (check_payload ctx span "this payload" Crossable) (arg_ty 2)
    | "Frozen$freeze" ->
        Option.iter
          (check_payload ctx span "this Frozen value" Deep_copyable)
          (arg_ty 1)
    | "Frozen$freeze_page" | "frozen_frozen_size" ->
        Option.iter
          (check_payload ctx span "this Frozen value" Deep_copyable)
          (arg_ty 0)
    | "Sender$send" ->
        Option.iter
          (check_payload ctx span "this channel element" Transferable)
          (arg_ty 2)
    | "Sender$try_send" ->
        Option.iter
          (check_payload ctx span "this channel element" Transferable)
          (arg_ty 1)
    | _ -> ());
    if ctx.unsafe_depth = 0 && List.mem base callback_bases then
      match List.rev args with
      | f :: _ -> (
          (match f.Hir.edesc with
          | Hir.Expr_closure _ -> ()
          | _ ->
              if not (is_named_fn ctx env f) then
                sync_error ctx f.Hir.espan
                  "this callback must be a closure literal or a named \
                   function, so the compiler can see its captures and prove \
                   the callback place cannot escape. A function value from a \
                   parameter, field, or container cannot be checked");
          match f.Hir.ety with
          | Hir.Ty_fn fty ->
              check_payload ctx span "the callback result type" Transferable
                fty.Hir.ret
          | _ -> ())
      | [] -> ())

let sync_callback_bases =
  [
    "Mutex$with";
    "Mutex$try_with";
    "Mutex$wait_until";
    "RwLock$read";
    "RwLock$try_read";
    "RwLock$write";
    "RwLock$try_write";
    "Frozen$read";
  ]

let sync_base_of_callee ctx (callee : Ast.expr) =
  match callee.edesc with
  | Ast.Expr_name [ id ] -> (
      match String.split_on_char '$' id.name with
      | owner :: method_name :: hash :: _
        when T.package_hash_matches ctx "sync" hash ->
          Some (owner ^ "$" ^ method_name)
      | _ -> None)
  | Ast.Expr_name [ a; b ] when a.name = "sync" -> Some b.name
  | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ a ]; _ }, b)
    when a.name = "sync" ->
      Some b.name
  | _ -> None
