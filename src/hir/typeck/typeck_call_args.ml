open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types
open Typeck_expr_common

(* Atomic ordering is part of the operation's meaning, so it is
   written as an enum variant and validated here. The parameter name
   in the sync package says which operation it belongs to. *)
let ordering_variant (e : Ast.expr) =
  match e.Ast.edesc with
  | Ast.Expr_name ids -> (
      match List.rev ids with
      | last :: _
        when List.mem last.Ast.name
               [ "relaxed"; "acquire"; "release"; "acq_rel"; "seq_cst" ] ->
          Some last.Ast.name
      | _ -> None)
  | Ast.Expr_field (_, id)
    when List.mem id.Ast.name
           [ "relaxed"; "acquire"; "release"; "acq_rel"; "seq_cst" ] ->
      Some id.Ast.name
  | Ast.Expr_dot_shorthand id
    when List.mem id.Ast.name
           [ "relaxed"; "acquire"; "release"; "acq_rel"; "seq_cst" ] ->
      Some id.Ast.name
  | _ -> None

let ordering_rank = function
  | "relaxed" -> 0
  | "acquire" | "release" -> 1
  | "acq_rel" -> 2
  | _ -> 3

let check_ordering ctx pname (a : Ast.arg) =
  let allowed =
    match pname with
    | Some "load_ordering" -> Some [ "relaxed"; "acquire"; "seq_cst" ]
    | Some "store_ordering" -> Some [ "relaxed"; "release"; "seq_cst" ]
    | Some "fence_ordering" ->
        Some [ "acquire"; "release"; "acq_rel"; "seq_cst" ]
    | Some "rmw_ordering" | Some "success" ->
        Some [ "relaxed"; "acquire"; "release"; "acq_rel"; "seq_cst" ]
    | Some "failure" -> Some [ "relaxed"; "acquire"; "seq_cst" ]
    | _ -> None
  in
  match allowed with
  | None -> None
  | Some allowed -> (
      match ordering_variant a.arg_expr with
      | None ->
          error ctx "E0318" a.arg_span
            "write the memory ordering as an enum variant at the call site, \
             for example `sync.Ordering.acquire`, so the compiler can check it \
             is valid for this operation";
          None
      | Some variant ->
          if not (List.mem variant allowed) then
            error ctx "E0318" a.arg_span
              ("memory ordering `" ^ variant
             ^ "` is not valid for this atomic operation. Use one of: "
             ^ String.concat ", " allowed);
          Some variant)

let rec mentions_atomic64 = function
  | Hir.Ty_named path -> List.mem "AtomicU64" path || List.mem "AtomicI64" path
  | Hir.Ty_pointer t
  | Hir.Ty_many_pointer t
  | Hir.Ty_sentinel_pointer (_, t)
  | Hir.Ty_optional t
  | Hir.Ty_range t
  | Hir.Ty_slice (t, _)
  | Hir.Ty_array (_, t)
  | Hir.Ty_vec (t, _) ->
      mentions_atomic64 t
  | Hir.Ty_tuple ts | Hir.Ty_union ts -> List.exists mentions_atomic64 ts
  | Hir.Ty_record fields ->
      List.exists (fun (_, t, _) -> mentions_atomic64 t) fields
  | Hir.Ty_error_union (t, _) -> mentions_atomic64 t
  | Hir.Ty_fn f ->
      List.exists (fun (_, t, _) -> mentions_atomic64 t) f.Hir.params
      || mentions_atomic64 f.Hir.ret
  | Hir.Ty_join_handle t -> mentions_atomic64 t
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_error | Hir.Ty_literal _ | Hir.Ty_null
  | Hir.Ty_module _ | Hir.Ty_type | Hir.Ty_invalid ->
      false

let check_against ctx env span (fn_ty : Hir.fn_ty) args ~check_expr ~skip_first
    =
  let params =
    if skip_first then
      match fn_ty.Hir.params with _ :: rest -> rest | [] -> []
    else fn_ty.Hir.params
  in
  let fixed, rest =
    List.partition (fun (_, _, is_rest) -> not is_rest) params
  in
  let rest_elem =
    match rest with
    | (_, Hir.Ty_slice (elem, _), _) :: _ -> Some elem
    | _ -> None
  in
  let total_args = List.length args in
  (* Bind first, check in written order: D-SYN-9 evaluates arguments left
     to right as written, while named arguments bind by parameter name.
     HIR keeps written order; MIR reorders values into parameter order. *)
  let consumed = ref [] in
  List.iter
    (fun (a : Ast.arg) ->
      match a.arg_name with
      | Some id -> (
          let name = id.Ast.name in
          if List.mem name !consumed then
            error ctx "E0302" a.arg_span
              ("duplicate named argument `" ^ name ^ "`");
          match
            List.find_opt (fun (pname, _, _) -> pname = Some name) fixed
          with
          | Some _ -> consumed := name :: !consumed
          | None ->
              error ctx "E0302" a.arg_span ("no parameter named `" ^ name ^ "`")
          )
      | None -> ())
    args;
  let remaining =
    ref
      (List.filter
         (fun (pname, _, _) ->
           match pname with
           | Some n -> not (List.mem n !consumed)
           | None -> true)
         fixed)
  in
  let positional_args =
    List.filter (fun (a : Ast.arg) -> a.arg_name = None) args
  in
  (* A spread fills the whole rest parameter, so it must be the only
     rest argument: no positional rest elements beside it and no
     second spread. Fixed parameters before it may still be filled
     positionally or by name. *)
  (match rest_elem with
  | Some _ -> (
      let rest_args =
        List.filteri (fun i _ -> i >= List.length !remaining) positional_args
      in
      let spreads = List.filter (fun (a : Ast.arg) -> a.arg_spread) rest_args in
      match spreads with
      | _ :: (second : Ast.arg) :: _ ->
          error ctx "E0302" second.arg_span
            "only one spread argument is allowed, and it must be the only rest \
             argument. Pass the other values one by one instead"
      | [ (only : Ast.arg) ] when List.length rest_args > 1 ->
          error ctx "E0302" only.arg_span
            "a spread argument must be the only rest argument. Remove the \
             other rest arguments, or pass every value one by one without the \
             spread"
      | _ -> ())
  | None -> ());
  let too_many_reported = ref false in
  let orderings = ref [] in
  if
    ctx.target.Va_base.Target.ptr_bits < 64
    && (List.exists (fun (_, t, _) -> mentions_atomic64 t) fn_ty.Hir.params
       || mentions_atomic64 fn_ty.Hir.ret)
  then
    error ctx "E0300" span
      "64-bit atomics are not supported on this target, and VA does not        \
       fall back to a lock. Use a pointer-sized atomic instead";
  let check_one (pname : string option) (a : Ast.arg) expected =
    (match expected with
    | Some (Hir.Ty_named path) when List.mem "Ordering" path -> (
        match check_ordering ctx pname a with
        | Some variant ->
            orderings := (pname, variant, a.arg_span) :: !orderings
        | None -> ())
    | _ -> ());
    let he : Hir.expr = check_expr ctx env ~expected a.arg_expr in
    (match expected with
    | Some t ->
        if not (T.assignable ctx he.ety t) then
          let expected_s, found_s = Hir_pp.mismatch_pair t he.ety in
          error ctx "E0303" a.arg_span
            ("argument type mismatch: expected " ^ expected_s ^ ", found "
           ^ found_s)
    | None -> ());
    {
      Hir.aname = Option.map (fun id -> id.Ast.name) a.arg_name;
      aspread = a.arg_spread;
      aexpr = he;
      aspan = a.arg_span;
    }
  in
  (* Passing an address (or a known pointer alias) to a call may mutate
     the target, so any earlier check on it no longer holds. *)
  List.iter
    (fun (a : Ast.arg) ->
      let rec root (e : Ast.expr) =
        match e.Ast.edesc with
        | Ast.Expr_name [ id ] -> Some id.Ast.name
        | Ast.Expr_field (r, _) | Ast.Expr_index (r, _) -> root r
        | _ -> None
      in
      match a.arg_expr.Ast.edesc with
      | Ast.Expr_unary (Ast.Addr, operand) -> (
          match root operand with
          | Some name -> invalidate_narrowing ctx env name
          | None -> ())
      | Ast.Expr_name [ id ] -> (
          match
            List.find_opt
              (fun (ptr, _, _, _) -> ptr = id.Ast.name)
              !(ctx.aliases)
          with
          | Some (_, target, _, _) ->
              let root_name =
                match String.index_opt target '.' with
                | Some i -> String.sub target 0 i
                | None -> target
              in
              invalidate_narrowing ctx env root_name
          | None -> ())
      | _ -> ())
    args;
  let hargs =
    List.map
      (fun (a : Ast.arg) ->
        match a.arg_name with
        | Some id -> (
            match
              List.find_opt
                (fun (pname, _, _) -> pname = Some id.Ast.name)
                fixed
            with
            | Some (pname, ty, _) -> check_one pname a (Some ty)
            | None -> check_one None a None)
        | None -> (
            match !remaining with
            | (pname, ty, _) :: prest ->
                remaining := prest;
                if a.arg_spread then (
                  error ctx "E0302" a.arg_span
                    "spread argument only allowed for a rest parameter";
                  check_one pname a None)
                else check_one pname a (Some ty)
            | [] -> (
                match rest_elem with
                | Some elem ->
                    if a.arg_spread then (
                      let he =
                        check_expr ctx env
                          ~expected:(Some (Hir.Ty_slice (elem, true)))
                          a.arg_expr
                      in
                      (match he.ety with
                      | Hir.Ty_slice (e, _) | Hir.Ty_array (_, e) ->
                          if not (T.assignable ctx e elem) then
                            error ctx "E0303" a.arg_span
                              ("spread element type mismatch: expected "
                             ^ Hir_pp.ty_to_string elem ^ ", found "
                             ^ Hir_pp.ty_to_string e)
                      | Hir.Ty_str when elem = Hir.Ty_int Hir.U8 -> ()
                      | t ->
                          error ctx "E0303" a.arg_span
                            ("cannot spread a value of type "
                           ^ Hir_pp.ty_to_string t
                           ^ " into a rest parameter of "
                           ^ Hir_pp.ty_to_string elem
                           ^ ". Spread an array or slice of that element type, \
                              or pass values one by one"));
                      {
                        Hir.aname = None;
                        aspread = true;
                        aexpr = he;
                        aspan = a.arg_span;
                      })
                    else check_one None a (Some elem)
                | None ->
                    if fn_ty.Hir.variadic then check_one None a None
                    else (
                      if a.arg_spread then
                        error ctx "E0302" a.arg_span
                          "spread argument only allowed for a rest parameter"
                      else if not !too_many_reported then (
                        too_many_reported := true;
                        error ctx "E0302" span
                          ("too many arguments: expected "
                          ^ string_of_int (List.length fixed)
                          ^ ", got " ^ string_of_int total_args));
                      check_one None a None))))
      args
  in
  (match
     ( List.find_opt (fun (n, _, _) -> n = Some "success") !orderings,
       List.find_opt (fun (n, _, _) -> n = Some "failure") !orderings )
   with
  | Some (_, success, _), Some (_, failure, fspan)
    when ordering_rank failure > ordering_rank success ->
      error ctx "E0318" fspan
        ("the failure ordering `" ^ failure
       ^ "` is stronger than the success ordering `" ^ success
       ^ "`. Weaken the failure ordering or strengthen the success ordering")
  | _ -> ());
  if !remaining <> [] then begin
    (* The old no-argument with_cancel() form: name the allocator
       form instead of a bare arity count. Recognized by its exact
       signature shape, the only one of its kind. *)
    let is_with_cancel =
      match (fixed, fn_ty.Hir.ret) with
      | ( [ (_, Hir.Ty_named [ "mem"; "Allocator" ], _) ],
          Hir.Ty_error_union
            ( Hir.Ty_tuple
                [
                  Hir.Ty_named [ "backdrop"; "OwnedBackdrop" ];
                  Hir.Ty_named [ "backdrop"; "CancelSource" ];
                ],
              [ [ "mem"; "AllocError" ] ] ) ) ->
          total_args = 0
      | _ -> false
    in
    if is_with_cancel then
      error ctx "E0302" span
        "backdrop.with_cancel takes an allocator: write \
         `backdrop.with_cancel(alloc)`, which returns \
         `[backdrop.OwnedBackdrop, backdrop.CancelSource] | mem.AllocError`. \
         The node storage comes from that allocator and is retained until the \
         allocator is torn down; derive views with `owned.backdrop()` and \
         close the owned handle exactly once"
    else
      error ctx "E0302" span
        ("too few arguments: expected "
        ^ string_of_int (List.length fixed)
        ^ ", got " ^ string_of_int total_args)
  end;
  hargs

(* thread.spawn(f, [args]): the argument tuple is checked against the
   spawned function's parameters, so literals take the parameter
   types (an i64 parameter gets an i64 literal, not the i32 default)
   and a mismatched tuple is a diagnostic here instead of invalid
   LLVM from the spawn trampoline. *)
let check_spawn_args ctx env span args ~check_expr =
  let mk_arg (a : Ast.arg) he =
    { Hir.aname = None; aspread = a.arg_spread; aexpr = he; aspan = a.arg_span }
  in
  List.iter
    (fun (a : Ast.arg) ->
      if a.arg_spread then
        error ctx "E0302" a.arg_span
          "thread.spawn does not take a spread argument. Write \
           `thread.spawn(f, [args])` with the arguments in a tuple";
      match a.arg_name with
      | Some id ->
          error ctx "E0302" a.arg_span
            ("thread.spawn arguments are positional, so `" ^ id.name
           ^ ":` does not belong here. Write `thread.spawn(f, [args])`")
      | None -> ())
    args;
  match args with
  | [] ->
      error ctx "E0302" span
        "thread.spawn takes a function, and an argument tuple when the \
         function takes arguments: `thread.spawn(f)` or `thread.spawn(f, \
         [args])`";
      []
  | f_arg :: rest ->
      (match rest with
      | _ :: (extra : Ast.arg) :: _ ->
          error ctx "E0302" extra.arg_span
            "thread.spawn takes a function and one argument tuple: \
             `thread.spawn(f, [args])`. Put every argument inside the tuple"
      | _ -> ());
      let hf = check_expr ctx env ~expected:None f_arg.arg_expr in
      let params =
        match hf.Hir.ety with
        | Hir.Ty_fn f -> Some f.Hir.params
        | Hir.Ty_invalid -> None
        | t ->
            error ctx "E0303" f_arg.arg_span
              ("thread.spawn takes a function, found " ^ Hir_pp.ty_to_string t
             ^ ". Spawn a named function or a closure literal");
            None
      in
      let hrest =
        match (rest, params) with
        | [], Some (_ :: _ as ps) ->
            error ctx "E0302" span
              ("the spawned function takes "
              ^ string_of_int (List.length ps)
              ^ " argument(s), so pass them as a tuple: `thread.spawn(f, \
                 [args])`");
            []
        | [], _ -> []
        | (a : Ast.arg) :: _, None ->
            [ mk_arg a (check_expr ctx env ~expected:None a.arg_expr) ]
        | (a : Ast.arg) :: _, Some ps ->
            let param_tys = List.map (fun (_, t, _) -> t) ps in
            let list_len =
              match a.arg_expr.Ast.edesc with
              | Ast.Expr_list elems -> Some (List.length elems)
              | _ -> None
            in
            let arity_mismatch =
              match list_len with
              | Some n -> n <> List.length param_tys
              | None -> false
            in
            if arity_mismatch then
              error ctx "E0302" a.arg_span
                ("the spawned function takes "
                ^ string_of_int (List.length param_tys)
                ^ " argument(s), but the argument tuple has "
                ^ string_of_int (Option.value list_len ~default:0)
                ^ ". Match the tuple to the function's parameters");
            let expected =
              match (list_len, param_tys) with
              | None, [ single ] -> single
              | _ -> Hir.Ty_tuple param_tys
            in
            let he =
              check_expr ctx env
                ~expected:(if arity_mismatch then None else Some expected)
                a.arg_expr
            in
            (* A tuple literal takes the expected tuple type even when
               an element does not fit, so check elements directly. *)
            (match he.Hir.edesc with
            | Hir.Expr_list elems when List.length elems = List.length param_tys
              ->
                List.iter2
                  (fun (elem : Hir.expr) param_ty ->
                    if not (T.assignable ctx elem.Hir.ety param_ty) then
                      let expected_s, found_s =
                        Hir_pp.mismatch_pair param_ty elem.Hir.ety
                      in
                      error ctx "E0303" elem.Hir.espan
                        ("spawn argument type mismatch: expected " ^ expected_s
                       ^ ", found " ^ found_s
                       ^ ". Convert the value to the parameter type it fills"))
                  elems param_tys
            | _ -> ());
            (match he.Hir.ety with
            | Hir.Ty_tuple elems ->
                if
                  (not arity_mismatch)
                  && List.length elems <> List.length param_tys
                then
                  error ctx "E0302" a.arg_span
                    ("the spawned function takes "
                    ^ string_of_int (List.length param_tys)
                    ^ " argument(s), but the argument tuple has "
                    ^ string_of_int (List.length elems)
                    ^ ". Match the tuple to the function's parameters")
                else if
                  (not arity_mismatch)
                  && not (T.assignable ctx he.Hir.ety expected)
                then
                  let expected_s, found_s =
                    Hir_pp.mismatch_pair expected he.Hir.ety
                  in
                  error ctx "E0303" a.arg_span
                    ("spawn argument type mismatch: expected " ^ expected_s
                   ^ ", found " ^ found_s
                   ^ ". Convert each value to the parameter type it fills")
            | Hir.Ty_invalid -> ()
            | t -> (
                match param_tys with
                | [ single ] when t = single -> ()
                | [ single ] ->
                    error ctx "E0303" a.arg_span
                      ("spawn argument type mismatch: expected "
                     ^ Hir_pp.ty_to_string single ^ ", found "
                     ^ Hir_pp.ty_to_string t
                     ^ ". Pass the argument in a tuple, `thread.spawn(f, \
                        [value])`, converting it to the parameter type first \
                        if needed")
                | _ ->
                    error ctx "E0303" a.arg_span
                      ("thread.spawn arguments go in a tuple matching the \
                        function's parameters, expected "
                      ^ Hir_pp.ty_to_string expected
                      ^ ", found " ^ Hir_pp.ty_to_string t)));
            [ mk_arg a he ]
      in
      mk_arg f_arg hf :: hrest
