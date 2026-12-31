open Typeck_state
module Ast = Va_syntax.Ast

(** Compile-time value tracking for bindings: which local names are known at
    compile time, and range checking of comptime const values. *)

let pattern_names (pat : Ast.pattern) =
  let rec go acc (p : Ast.pattern) =
    match p.pat_desc with
    | Ast.Pat_name id -> id.name :: acc
    | Ast.Pat_tuple pats -> List.fold_left go acc pats
    | Ast.Pat_record (_, fields) ->
        List.fold_left
          (fun acc (id, sub) ->
            match sub with Some p -> go acc p | None -> id.Ast.name :: acc)
          acc fields
    | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
    | Ast.Pat_type _ | Ast.Pat_invalid ->
        acc
  in
  go [] pat

(* A name bound at runtime shadows any comptime const of the same name for
   the rest of the block. *)
let shadow_comptime ctx names =
  {
    ctx with
    comptime_consts =
      List.filter
        (fun (name, _) -> not (List.mem name names))
        ctx.comptime_consts;
    local_comptime =
      List.filter (fun name -> not (List.mem name names)) ctx.local_comptime;
    const_widths =
      List.filter (fun (name, _) -> not (List.mem name names)) ctx.const_widths;
  }

let add_comptime ?width ctx name value =
  {
    ctx with
    comptime_consts =
      (name, value) :: List.remove_assoc name ctx.comptime_consts;
    local_comptime = name :: List.filter (( <> ) name) ctx.local_comptime;
    const_widths =
      (match width with
      | Some w -> (name, w) :: List.remove_assoc name ctx.const_widths
      | None -> List.remove_assoc name ctx.const_widths);
  }

(* True when [init] reads a runtime local/parameter, which can never be a
   compile-time value even if a comptime const shares its name. *)
let reads_runtime_local ctx env init =
  List.exists
    (fun name ->
      (not (List.mem name ctx.local_comptime))
      && (not (List.mem name ctx.current_comptime_params))
      &&
      match Name_res.lookup env name with
      | Some sym ->
          sym.Name_res.skind = Name_res.Local
          || sym.Name_res.skind = Name_res.Param
      | None -> false)
    (Typeck_comptime_env.free_names init)

let eval_const_init ctx init =
  Typeck_comptime.eval_result ~consts:ctx.comptime_consts ~fns:ctx.comptime_fns
    ~layout:(Typeck_layout.layout_of_ast_ty ctx)
    ~offset:(Typeck_layout.offset_of_ast_ty ctx)
    ~type_pred:(Typeck_mem_gate.type_pred_of_ast ctx)
    ~type_eq:(Typeck_mem_gate.type_eq_of_ast ctx)
    ~vec_shape:(Typeck_layout.vec_shape_of_ast_ty ctx)
    init

let rec width_name_of_ty = function
  | Hir.Ty_int Hir.I8 -> Some "i8"
  | Hir.Ty_int Hir.I16 -> Some "i16"
  | Hir.Ty_int Hir.I32 -> Some "i32"
  | Hir.Ty_int Hir.I64 -> Some "i64"
  | Hir.Ty_int Hir.Isize -> Some "isize"
  | Hir.Ty_int Hir.U8 -> Some "u8"
  | Hir.Ty_int Hir.U16 -> Some "u16"
  | Hir.Ty_int Hir.U32 -> Some "u32"
  | Hir.Ty_int Hir.U64 -> Some "u64"
  | Hir.Ty_int Hir.Usize -> Some "usize"
  | Hir.Ty_char -> Some "char"
  | Hir.Ty_vec (lane, _) -> (
      (* A vector binding's width is its lane width. *)
      match lane with
      | Hir.Ty_bool -> Some "bool"
      | Hir.Ty_float 32 -> Some "f32"
      | Hir.Ty_float _ -> Some "f64"
      | _ -> width_name_of_ty lane)
  | _ -> None

let check_const_range ctx span name annotated value =
  (match (annotated, value) with
  | Some (Hir.Ty_vec (lane, _)), Typeck_comptime.VVec (_, elems) -> (
      match width_name_of_ty lane with
      | Some width -> (
          match Typeck_comptime_arith.int_range_of_name width with
          | Some (lo, hi) ->
              List.iter
                (function
                  | Typeck_comptime.VInt n when n < lo || n > hi ->
                      error ctx "E0318" span
                        ("comptime const `" ^ name ^ "` has a lane with value "
                       ^ Int64.to_string n ^ ", which does not fit in " ^ width
                       ^ ". Use a wider lane type or change the initializer")
                  | _ -> ())
                elems
          | None -> ())
      | None -> ())
  | _ -> ());
  match (annotated, value) with
  | Some ty, Typeck_comptime.VInt n -> (
      match width_name_of_ty ty with
      | Some width -> (
          match Typeck_comptime_arith.int_range_of_name width with
          | Some (lo, hi) when n < lo || n > hi ->
              error ctx "E0318" span
                ("comptime const `" ^ name ^ "` has value " ^ Int64.to_string n
               ^ ", which does not fit in " ^ width
               ^ ". Use a wider type or change the initializer")
          | _ -> ())
      | None -> ())
  | _ -> ()

(* Extract per-name values from a destructured plain const initializer. *)
let rec const_pattern_values (pat : Ast.pattern) value =
  match (pat.pat_desc, value) with
  | Ast.Pat_name id, v -> Some [ (id.name, v) ]
  | Ast.Pat_tuple pats, Typeck_comptime.VArray elems
    when List.length pats = List.length elems ->
      let parts = List.map2 const_pattern_values pats elems in
      if List.exists Option.is_none parts then None
      else Some (List.concat_map Option.get parts)
  | Ast.Pat_record (_, fields), Typeck_comptime.VRecord (_, values) ->
      let parts =
        List.map
          (fun (id, sub) ->
            match List.assoc_opt id.Ast.name values with
            | Some v -> (
                match sub with
                | Some p -> const_pattern_values p v
                | None -> Some [ (id.Ast.name, v) ])
            | None -> None)
          fields
      in
      if List.exists Option.is_none parts then None
      else Some (List.concat_map Option.get parts)
  | Ast.Pat_wildcard, _ -> Some []
  | _ -> None

(* Evaluate module-level [comptime const] and plain [const] initializers
   to a fixpoint, so forward references work regardless of declaration
   order. Plain consts that are not compile-time evaluable are simply
   runtime values and stay silent; comptime consts that cannot be
   evaluated (including cycles) are reported once, with a placeholder
   value left behind so uses do not cascade into more errors. *)
let eval_module_consts ctx fns seeded seeded_widths (items : Ast.item list) =
  let entries =
    List.filter_map
      (fun (item : Ast.item) ->
        match item.idesc with
        | Ast.Item_binding
            {
              bkind = (Ast.Bind_comptime_const | Ast.Bind_const) as kind;
              bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
              bty;
              binit = Some init;
              _;
            } ->
            Some
              ( id.name,
                kind = Ast.Bind_comptime_const,
                init,
                item.ispan,
                Typeck_comptime_env.width_of_ast_ty bty )
        | _ -> None)
      items
  in
  let rec fixpoint acc widths pending =
    let progressed, acc, widths, still_pending =
      List.fold_left
        (fun (progressed, acc, widths, still)
             ((name, _, init, _, width) as entry) ->
          let ctx =
            {
              ctx with
              comptime_consts = acc;
              const_widths = widths;
              comptime_fns = fns;
            }
          in
          match eval_const_init ctx init with
          | Ok value ->
              ( true,
                (name, value) :: acc,
                (match width with
                | Some w -> (name, w) :: List.remove_assoc name widths
                | None -> widths),
                still )
          | Error _ -> (progressed, acc, widths, entry :: still))
        (false, acc, widths, []) pending
    in
    if progressed && still_pending <> [] then
      fixpoint acc widths (List.rev still_pending)
    else (acc, widths, List.rev still_pending)
  in
  let acc, widths, pending = fixpoint seeded seeded_widths entries in
  let pending_names = List.map (fun (name, _, _, _, _) -> name) pending in
  let failed, errors, acc =
    List.fold_left
      (fun (failed, errors, acc) (name, is_comptime, init, span, _) ->
        if not is_comptime then (failed, errors, acc)
        else
          let ctx =
            {
              ctx with
              comptime_consts = acc;
              const_widths = widths;
              comptime_fns = fns;
            }
          in
          let reason =
            match eval_const_init ctx init with
            | Ok _ -> None
            | Error reason -> reason
          in
          let message =
            match reason with
            | Some msg ->
                "comptime const `" ^ name
                ^ "` cannot be computed at compile time: " ^ msg
            | None -> (
                match
                  List.find_opt
                    (fun ref_name -> List.mem ref_name pending_names)
                    (Typeck_comptime_env.free_names init)
                with
                | Some ref_name ->
                    "comptime const `" ^ name ^ "` depends on `" ^ ref_name
                    ^ "`, which is not a known compile-time value. Check for a \
                       cycle between comptime consts, or a runtime initializer \
                       in `" ^ ref_name ^ "`"
                | None ->
                    "comptime const `" ^ name
                    ^ "` must be known at compile time, but its initializer is \
                       not compile-time evaluable. Use literals, other \
                       comptime consts, @size_of/@align_of/@offset_of, or a \
                       plain `const` for a runtime value")
          in
          ( name :: failed,
            (span, message) :: errors,
            (name, Typeck_comptime.VInt 0L) :: acc ))
      ([], [], acc) pending
  in
  (acc, widths, failed, List.rev errors)

(* After a plain binding: names whose initializer is a compile-time
   value become visible to comptime; anything else shadows a comptime
   const of the same name. *)
let comptime_ctx_of_init ?width ctx env pat init =
  let names = pattern_names pat in
  if reads_runtime_local ctx env init then shadow_comptime ctx names
  else
    match eval_const_init ctx init with
    | Ok value -> (
        match const_pattern_values pat value with
        | Some entries ->
            List.fold_left
              (fun ctx (name, v) ->
                add_comptime
                  ?width:(if List.length entries = 1 then width else None)
                  ctx name v)
              ctx entries
        | None -> shadow_comptime ctx names)
    | Error _ -> shadow_comptime ctx names
