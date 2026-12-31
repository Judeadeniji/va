open Typeck_state
module T = Typeck_types

(* #[synchronized] validation, v1 (stdlib declarations only; the
   attribute gate in Typeck_attrs rejects user types). The attribute
   is a claim the compiler checks against the complete safe
   interface, on every build:

   - every field is private;
   - no pub/pub(package) method (or free function taking the type)
     returns a pointer, slice, string view, function value, join
     handle, or an aggregate containing one, except the synchronized
     type itself, another synchronized type, a sync/atomic handle, or
     the frame-bound backdrop.Backdrop view, whose internals are not
     exposed by the return;
   - every such method body is classified: shared state (anything
     derived from the receiver or a synchronized parameter) may be
     touched only through a runtime extern ([__va_*]), a method on a
     synchronized/atomic/sync-handle receiver, or a local helper that
     itself classifies under the same rules with the derived value as
     its tainted parameter. Dereferencing, indexing, slicing,
     address-of, storing through a place, capturing in a closure,
     spawning, calling a function value, touching a mutable module
     global, or handing a derived value to any other callee is
     unclassifiable and fails the declaration, naming the method.
     A body that never touches derived state touches no shared state
     and also passes.

   The classifier is deliberately strict: a future method exposing
   unsynchronized state breaks transferability loudly here instead
   of silently at call sites. *)

type fn_info = {
  fname : string;
  fvis : Hir.visibility;
  fparams : (string option * Hir.ty) list;
  fret : Hir.ty;
  fextern : string option;
  fbody : Hir.block option;
  fspan : Va_base.Span.t;
}

exception Unclassifiable of string

let fail reason = raise (Unclassifiable reason)

let base_name path =
  match List.rev path with
  | last :: _ -> (
      match String.index_opt last '$' with
      | Some i -> String.sub last 0 i
      | None -> last)
  | [] -> ""

let is_sync_handle_path path =
  List.mem (base_name path)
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
      "AtomicBool";
      "AtomicU8";
      "AtomicU32";
      "AtomicU64";
      "AtomicUsize";
      "AtomicI32";
      "AtomicI64";
      "AtomicIsize";
      "AtomicPtr";
    ]
  && (List.mem "sync" path || List.exists (fun n -> String.contains n '$') path)

let canonical ctx path =
  match T.resolve_named_path ctx path with Some p -> p | None -> path

let is_synchronized_path ctx path =
  List.mem path ctx.synchronized_types
  || List.mem (canonical ctx path) ctx.synchronized_types

let is_backdrop_view_path ctx path =
  canonical ctx path = [ "backdrop"; "Backdrop" ]
  || (T.in_stdlib_package ctx "backdrop" && path = [ "Backdrop" ])

let is_synchronized_ty ctx = function
  | Hir.Ty_named path -> is_synchronized_path ctx path
  | _ -> false

(* A return type exposes internal state when a pointer, slice, string
   view, function value, or join handle is reachable from it without
   passing through a synchronized/sync-handle type or the backdrop
   view, whose private internals stay private. *)
let rec exposes ctx seen ty =
  match ty with
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_slice _ | Hir.Ty_str | Hir.Ty_fn _ | Hir.Ty_join_handle _ ->
      true
  | Hir.Ty_named path -> (
      let canon = canonical ctx path in
      if
        is_synchronized_path ctx path
        || is_sync_handle_path canon
        || is_backdrop_view_path ctx path
        || List.mem canon seen
      then false
      else
        let seen = canon :: seen in
        match T.struct_fields ctx path with
        | Some fields ->
            List.exists (fun (f : Hir.field) -> exposes ctx seen f.fty) fields
        | None -> (
            match T.enum_variants ctx path with
            | Some (_, variants) ->
                List.exists
                  (fun (v : Hir.variant) ->
                    List.exists
                      (fun (f : Hir.field) -> exposes ctx seen f.fty)
                      v.vpayload)
                  variants
            | None -> (
                match path with
                | [ name ] -> (
                    match List.assoc_opt name ctx.decls.aliases with
                    | Some ast_ty -> exposes ctx seen (T.resolve_ty ctx ast_ty)
                    | None -> false)
                | _ -> (
                    match
                      List.find_opt
                        (fun (n, _, _) -> [ n ] = path)
                        ctx.imported_aliases
                    with
                    | Some (_, target, _) -> exposes ctx seen target
                    | None -> false))))
  | Hir.Ty_optional inner | Hir.Ty_range inner -> exposes ctx seen inner
  | Hir.Ty_array (_, inner) | Hir.Ty_vec (inner, _) -> exposes ctx seen inner
  | Hir.Ty_tuple members | Hir.Ty_union members ->
      List.exists (exposes ctx seen) members
  | Hir.Ty_record fields ->
      List.exists (fun (_, t, _) -> exposes ctx seen t) fields
  | Hir.Ty_error_union (inner, _) -> exposes ctx seen inner
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

type env = {
  ctx : ctx;
  fns : fn_info list;
  var_globals : string list;
  tainted : string list;
  params : string list;
  visited : string list;
}

let rec tainted env (e : Hir.expr) =
  match e.edesc with
  | Hir.Expr_name [ name ] -> List.mem name env.tainted
  | Hir.Expr_name _ | Hir.Expr_literal _ | Hir.Expr_null
  | Hir.Expr_dot_shorthand _ | Hir.Expr_type _ | Hir.Expr_unreachable
  | Hir.Expr_invalid ->
      false
  | Hir.Expr_field (base, _) | Hir.Expr_tuple_index (base, _) ->
      tainted env base
  | Hir.Expr_record (_, fields) ->
      List.exists (fun (_, fe) -> tainted env fe) fields
  | Hir.Expr_list elems -> List.exists (tainted env) elems
  | Hir.Expr_unary (_, inner)
  | Hir.Expr_propagate inner
  | Hir.Expr_unwrap_optional inner ->
      tainted env inner
  | Hir.Expr_call (_, _, args) ->
      is_synchronized_ty env.ctx e.ety
      || is_backdrop_view_path env.ctx
           (match e.ety with Hir.Ty_named p -> p | _ -> [])
      || List.exists (fun (a : Hir.arg) -> tainted env a.aexpr) args
  | Hir.Expr_intrinsic (_, _, _, args) -> List.exists (tainted env) args
  | Hir.Expr_block block | Hir.Expr_unsafe block | Hir.Expr_comptime block -> (
      match List.rev block.bstmts with
      | { Hir.sdesc = Hir.Stmt_expr last; _ } :: _ -> tainted env last
      | _ -> false)
  | Hir.Expr_if (_, _, then_block, else_branch, _) -> (
      tainted env
        { Hir.ety = e.ety; edesc = Hir.Expr_block then_block; espan = e.espan }
      ||
      match else_branch with
      | Some (Hir.Else_block b) ->
          tainted env
            { Hir.ety = e.ety; edesc = Hir.Expr_block b; espan = e.espan }
      | Some (Hir.Else_if inner) -> tainted env inner
      | None -> false)
  | Hir.Expr_binary (_, a, b) -> tainted env a || tainted env b
  | Hir.Expr_range (a, b, _) ->
      Option.fold ~none:false ~some:(tainted env) a
      || Option.fold ~none:false ~some:(tainted env) b
  | Hir.Expr_index (base, _) | Hir.Expr_slice (base, _, _, _) ->
      tainted env base
  | Hir.Expr_switch _ | Hir.Expr_while _ | Hir.Expr_closure _ | Hir.Expr_asm _
    ->
      false

let pattern_names (p : Hir.pattern) =
  let rec go acc (p : Hir.pattern) =
    match p.pdesc with
    | Hir.Pat_name name -> name :: acc
    | Hir.Pat_tuple pats -> List.fold_left go acc pats
    | Hir.Pat_record (_, fields) ->
        List.fold_left (fun acc (_, sub) -> go acc sub) acc fields
    | Hir.Pat_wildcard | Hir.Pat_literal _ | Hir.Pat_range _ | Hir.Pat_path _
    | Hir.Pat_type _ | Hir.Pat_invalid ->
        acc
  in
  go [] p

let param_names fn = List.filter_map fst fn.fparams
