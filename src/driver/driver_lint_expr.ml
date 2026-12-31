open Va_base
module Ast = Va_syntax.Ast
module Scan = Driver_lint_scan

(* Pure-expression shape checks for the newer lint families. Pure
   means evaluating the expression again cannot change anything:
   no calls, no propagation, no unwrapping, no blocks. Indexing is
   allowed because a repeated index panics or reads the same slot. *)
let rec is_pure (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_name _ | Ast.Expr_literal _ | Ast.Expr_dot_shorthand _
  | Ast.Expr_null ->
      true
  | Ast.Expr_binary (_, a, b) -> is_pure a && is_pure b
  | Ast.Expr_unary (Ast.Deref, _) | Ast.Expr_unary (Ast.Addr, _) -> false
  | Ast.Expr_unary (_, a) -> is_pure a
  | Ast.Expr_field (base, _) | Ast.Expr_tuple_index (base, _) -> is_pure base
  | Ast.Expr_index (base, index) -> is_pure base && is_pure index
  | Ast.Expr_slice (base, lo, hi, _) ->
      is_pure base
      && Option.value ~default:true (Option.map is_pure lo)
      && Option.value ~default:true (Option.map is_pure hi)
  | Ast.Expr_range (lo, hi, _) ->
      Option.value ~default:true (Option.map is_pure lo)
      && Option.value ~default:true (Option.map is_pure hi)
  | Ast.Expr_list elems -> List.for_all is_pure elems
  | Ast.Expr_record (_, fields) ->
      List.for_all (fun (_, fe) -> is_pure fe) fields
  | Ast.Expr_call _ | Ast.Expr_block _ | Ast.Expr_if _ | Ast.Expr_switch _
  | Ast.Expr_while _ | Ast.Expr_closure _ | Ast.Expr_intrinsic _
  | Ast.Expr_type _ | Ast.Expr_unsafe _ | Ast.Expr_comptime _ | Ast.Expr_asm _
  | Ast.Expr_propagate _ | Ast.Expr_unwrap_optional _ | Ast.Expr_vec _
  | Ast.Expr_unreachable | Ast.Expr_invalid ->
      false

let rec expr_equal (a : Ast.expr) (b : Ast.expr) =
  match (a.edesc, b.edesc) with
  | Ast.Expr_name xs, Ast.Expr_name ys ->
      List.map (fun (i : Ast.ident) -> i.name) xs
      = List.map (fun (i : Ast.ident) -> i.name) ys
  | Ast.Expr_literal x, Ast.Expr_literal y ->
      x.lkind = y.lkind && x.ltext = y.ltext
  | Ast.Expr_dot_shorthand x, Ast.Expr_dot_shorthand y -> x.name = y.name
  | Ast.Expr_null, Ast.Expr_null -> true
  | Ast.Expr_binary (op, x1, x2), Ast.Expr_binary (op2, y1, y2) ->
      op = op2 && expr_equal x1 y1 && expr_equal x2 y2
  | Ast.Expr_unary (op, x), Ast.Expr_unary (op2, y) ->
      op = op2 && expr_equal x y
  | Ast.Expr_field (x, f), Ast.Expr_field (y, g) ->
      f.name = g.name && expr_equal x y
  | Ast.Expr_tuple_index (x, i), Ast.Expr_tuple_index (y, j) ->
      i = j && expr_equal x y
  | Ast.Expr_index (x1, x2), Ast.Expr_index (y1, y2) ->
      expr_equal x1 y1 && expr_equal x2 y2
  | _ -> false

let is_literal (e : Ast.expr) =
  match e.edesc with Ast.Expr_literal _ -> true | _ -> false

let int_value (e : Ast.expr) = Scan.int_literal e
let is_zero_int e = int_value e = Some 0
let is_one_int e = int_value e = Some 1

let rec float_literal_value (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_literal lit when lit.lkind = Ast.Lit_float ->
      float_of_string_opt
        (String.concat "" (String.split_on_char '_' lit.ltext))
  | Ast.Expr_unary (Ast.Neg, inner) ->
      Option.map (fun f -> -.f) (float_literal_value inner)
  | _ -> None

let simple_name (e : Ast.expr) =
  match e.edesc with Ast.Expr_name [ id ] -> Some id.name | _ -> None

(* Float-typed by syntax alone: a float literal, a cast to f32/f64,
   or a name the caller knows is annotated f32/f64. *)
let rec floatish float_names (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_literal lit -> lit.lkind = Ast.Lit_float
  | Ast.Expr_name [ id ] -> List.mem id.name float_names
  | Ast.Expr_call ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, _) ->
      id.name = "f32" || id.name = "f64"
  | Ast.Expr_unary (Ast.Neg, inner) -> floatish float_names inner
  | Ast.Expr_binary
      ( ( Ast.Add | Ast.Sub | Ast.Mul | Ast.Div | Ast.Rem | Ast.Add_wrap
        | Ast.Sub_wrap | Ast.Mul_wrap | Ast.Add_sat | Ast.Sub_sat | Ast.Mul_sat
          ),
        a,
        b ) ->
      floatish float_names a || floatish float_names b
  | _ -> false

let known_int int_names (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_literal lit -> lit.lkind = Ast.Lit_int
  | Ast.Expr_name [ id ] -> List.mem id.name int_names
  | Ast.Expr_call ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, _) ->
      List.mem id.name
        [
          "i8"; "i16"; "i32"; "i64"; "u8"; "u16"; "u32"; "u64"; "isize"; "usize";
        ]
  | _ -> false

type warn_fn = Driver_lint_scan.warn_fn

let check_binary_lints ~float_names ~int_names (warn : warn_fn) (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_binary (op, a, b) ->
      let type_operand (x : Ast.expr) =
        match x.edesc with
        | Ast.Expr_type _ -> true
        | Ast.Expr_name path -> (
            match List.rev path with
            | last :: _ ->
                String.length last.name > 0
                && last.name.[0] >= 'A'
                && last.name.[0] <= 'Z'
                || List.mem last.name
                     [
                       "i8";
                       "i16";
                       "i32";
                       "i64";
                       "isize";
                       "u8";
                       "u16";
                       "u32";
                       "u64";
                       "usize";
                       "f32";
                       "f64";
                       "bool";
                       "char";
                       "str";
                       "void";
                       "never";
                       "error";
                       "type";
                     ]
            | [] -> false)
        | Ast.Expr_field (_, field) ->
            String.length field.name > 0
            && field.name.[0] >= 'A'
            && field.name.[0] <= 'Z'
        | _ -> false
      in
      let self_cmp =
        (not (type_operand a))
        && is_pure a && expr_equal a b
        && (not (is_literal a))
        && match op with Ast.Eq | Ast.Lt | Ast.Gt -> true | _ -> false
      in
      if self_cmp then
        warn "W0013" e.espan
          (match op with
          | Ast.Eq ->
              "this compares a value with itself, so it is always true unless \
               the value is NaN; if this is a NaN test write `x != x` or use \
               `math.is_nan(x)`, otherwise fix one side"
          | _ ->
              "this compares a value with itself, so it is always false; fix \
               one side of the comparison")
      else (
        (* Duplicate condition operand: a && a / a || a, pure only. *)
        (match op with
        | Ast.And | Ast.Or ->
            let rec flatten (x : Ast.expr) =
              match x.edesc with
              | Ast.Expr_binary (op2, x1, x2) when op2 = op ->
                  flatten x1 @ flatten x2
              | _ -> [ x ]
            in
            let operands = flatten e in
            let seen = ref [] in
            List.iter
              (fun operand ->
                if is_pure operand && List.exists (expr_equal operand) !seen
                then
                  warn "W0014" operand.espan
                    "this condition operand is repeated, so checking it again \
                     cannot change the outcome; remove the duplicate or fix it"
                else seen := operand :: !seen)
              operands
        | _ -> ());
        (* Float equality, exempting the NaN idiom and exact zero. *)
        (match op with
        | Ast.Eq | Ast.Not_eq ->
            let zero_side x =
              float_literal_value x = Some 0.0 || is_zero_int x
            in
            if
              (floatish float_names a || floatish float_names b)
              && (not (expr_equal a b))
              && (not (zero_side a || zero_side b))
              && not (is_literal a && is_literal b)
            then
              warn "W0017" e.espan
                "comparing floats for exact equality is fragile because most \
                 decimal values and results are rounded; compare against a \
                 tolerance, or use `math.is_nan(x)` for a NaN test"
        | _ -> ());
        (* Identity operations. Float +0 is exempt: -0.0 + 0 is +0.0,
           so x + 0 is only flagged for a known integer x. *)
        let identity keep msg =
          warn "W0015" e.espan
            ?fix:
              (Option.map
                 (fun (keep : Ast.expr) ->
                   {
                     Diagnostic.fix_title = "Remove identity operation";
                     fix_span = e.espan;
                     fix_text = None;
                     fix_from_span = Some keep.espan;
                   })
                 keep)
            msg
        in
        match op with
        | Ast.Add when is_zero_int b && known_int int_names a ->
            identity (Some a) "adding 0 does nothing; remove it"
        | Ast.Add when is_zero_int a && known_int int_names b ->
            identity (Some b) "adding 0 does nothing; remove it"
        | Ast.Sub when is_zero_int b || float_literal_value b = Some 0.0 ->
            identity (Some a) "subtracting 0 does nothing; remove it"
        | Ast.Mul when is_one_int b ->
            identity (Some a) "multiplying by 1 does nothing; remove it"
        | Ast.Mul when is_one_int a ->
            identity (Some b) "multiplying by 1 does nothing; remove it"
        | Ast.Div when is_one_int b ->
            identity (Some a) "dividing by 1 does nothing; remove it"
        | Ast.Bit_or when is_zero_int b ->
            identity (Some a) "bitwise or with 0 does nothing; remove it"
        | Ast.Bit_or when is_zero_int a ->
            identity (Some b) "bitwise or with 0 does nothing; remove it"
        | Ast.Bit_xor when is_zero_int b ->
            identity (Some a) "bitwise xor with 0 does nothing; remove it"
        | Ast.Bit_xor when is_zero_int a ->
            identity (Some b) "bitwise xor with 0 does nothing; remove it"
        | Ast.Shl when is_zero_int b ->
            identity (Some a) "shifting by 0 does nothing; remove it"
        | Ast.Shr when is_zero_int b ->
            identity (Some a) "shifting by 0 does nothing; remove it"
        | Ast.And when Scan.bool_literal b = Some true ->
            identity (Some a) "`&& true` does nothing; remove it"
        | Ast.And when Scan.bool_literal a = Some true ->
            identity (Some b) "`true &&` does nothing; remove it"
        | Ast.Or when Scan.bool_literal b = Some false ->
            identity (Some a) "`|| false` does nothing; remove it"
        | Ast.Or when Scan.bool_literal a = Some false ->
            identity (Some b) "`false ||` does nothing; remove it"
        | Ast.Eq | Ast.Not_eq -> (
            let bool_side, other =
              match (Scan.bool_literal a, Scan.bool_literal b) with
              | Some v, _ -> (Some v, b)
              | None, Some v -> (Some v, a)
              | None, None -> (None, a)
            in
            match bool_side with
            | Some v when not (is_literal other) ->
                let keep = op = Ast.Eq = v in
                identity
                  (if keep then Some other else None)
                  (if keep then
                     "comparing a bool with a bool literal does nothing; use \
                      the value directly"
                   else
                     "comparing a bool with a bool literal does nothing; use \
                      `!` on the value instead")
            | Some _ | None -> ())
        | _ -> ())
  | Ast.Expr_unary (Ast.Not, { Ast.edesc = Ast.Expr_unary (Ast.Not, inner); _ })
    ->
      warn "W0015" e.espan
        ~fix:
          {
            Diagnostic.fix_title = "Remove double negation";
            fix_span = e.espan;
            fix_text = None;
            fix_from_span = Some inner.espan;
          }
        "double negation `!!x` does nothing; use the value directly"
  | Ast.Expr_unary
      (Ast.Bit_not, { Ast.edesc = Ast.Expr_unary (Ast.Bit_not, inner); _ }) ->
      warn "W0015" e.espan
        ~fix:
          {
            Diagnostic.fix_title = "Remove double bitwise not";
            fix_span = e.espan;
            fix_text = None;
            fix_from_span = Some inner.espan;
          }
        "double bitwise not does nothing; remove both"
  | _ -> ()

let pure_call_names =
  [
    "is_nan";
    "is_inf";
    "trunc";
    "floor";
    "ceil";
    "round";
    "sqrt";
    "exp";
    "log";
    "sin";
    "cos";
    "abs";
    "min";
    "max";
    "clamp";
    "gcd";
    "checked_add";
    "checked_sub";
    "checked_mul";
    "wrapping_add";
    "wrapping_sub";
    "wrapping_mul";
    "saturating_add";
    "saturating_sub";
    "saturating_mul";
    "len";
    "is_empty";
  ]

(* A statement whose value is thrown away and which cannot do
   anything: a pure expression, or a call to a known pure function
   through a qualified path such as math.sqrt(x). Bare calls stay
   silent because a local function may have effects. *)
let check_discarded (warn : warn_fn) (e : Ast.expr) =
  let remove_fix =
    {
      Diagnostic.fix_title = "Remove discarded expression";
      fix_span = e.espan;
      fix_text = Some "";
      fix_from_span = None;
    }
  in
  match e.edesc with
  | Ast.Expr_call (callee, args) ->
      let qualified_pure =
        match callee.edesc with
        | Ast.Expr_name (_ :: _ :: _ as path) ->
            let last = List.nth path (List.length path - 1) in
            List.mem last.name pure_call_names
        | Ast.Expr_field (_, field) -> List.mem field.name pure_call_names
        | _ -> false
      in
      if
        qualified_pure
        && List.for_all (fun (a : Ast.arg) -> is_pure a.arg_expr) args
      then
        warn "W0016" e.espan ~fix:remove_fix
          "the result of this call is discarded and the call has no other \
           effect; use the value or remove the call"
  | Ast.Expr_intrinsic (id, _) ->
      if List.mem id.name [ "size_of"; "align_of"; "name_of" ] then
        warn "W0016" e.espan ~fix:remove_fix
          "the result of this intrinsic is discarded and it has no other \
           effect; use the value or remove it"
  | Ast.Expr_binary _ | Ast.Expr_unary _ | Ast.Expr_name _ | Ast.Expr_literal _
  | Ast.Expr_field _ | Ast.Expr_index _ | Ast.Expr_tuple_index _
  | Ast.Expr_dot_shorthand _ | Ast.Expr_null ->
      if is_pure e then
        warn "W0016" e.espan ~fix:remove_fix
          "this expression is evaluated and its value is discarded; use the \
           value or remove the expression"
  | _ -> ()

let rec stmt_diverges (s : Ast.stmt) =
  match s.sdesc with
  | Ast.Stmt_return _ | Ast.Stmt_break _ | Ast.Stmt_continue _ -> true
  | Ast.Stmt_expr e -> expr_diverges e
  | _ -> false

and expr_diverges (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_unreachable -> true
  | Ast.Expr_call ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, _) ->
      id.name = "panic"
  | Ast.Expr_block blk | Ast.Expr_unsafe blk | Ast.Expr_comptime blk ->
      block_diverges blk
  | Ast.Expr_if ife -> (
      block_diverges ife.if_then
      &&
      match ife.if_else with
      | Some (Ast.Else_block blk) -> block_diverges blk
      | Some (Ast.Else_if e) -> expr_diverges e
      | None -> false)
  | Ast.Expr_switch (_, arms) ->
      arms <> []
      && List.exists (fun (arm : Ast.arm) -> arm.arm_pat = None) arms
      && List.for_all (fun (arm : Ast.arm) -> block_diverges arm.arm_body) arms
  | _ -> false

and block_diverges (blk : Ast.block) =
  match List.rev blk.bstmts with last :: _ -> stmt_diverges last | [] -> false

(* An unsafe block with nothing in it that could need unsafe: no
   call, dereference, address-of, asm, intrinsic, closure, or access
   to a mutable module global. *)
let unsafe_unnecessary ~mutable_globals (blk : Ast.block) =
  let rec expr_opaque (e : Ast.expr) =
    match e.edesc with
    | Ast.Expr_call _ | Ast.Expr_intrinsic _ | Ast.Expr_asm _
    | Ast.Expr_closure _
    | Ast.Expr_unary (Ast.Deref, _)
    | Ast.Expr_unary (Ast.Addr, _) ->
        true
    | Ast.Expr_binary (_, a, b) -> expr_opaque a || expr_opaque b
    | Ast.Expr_unary (_, a) -> expr_opaque a
    (* Field and index access may go through a raw pointer, which
       needs unsafe, and syntax alone cannot tell. *)
    | Ast.Expr_field _ | Ast.Expr_tuple_index _ | Ast.Expr_index _
    | Ast.Expr_slice _ ->
        true
    | Ast.Expr_range (lo, hi, _) ->
        Option.value ~default:false (Option.map expr_opaque lo)
        || Option.value ~default:false (Option.map expr_opaque hi)
    | Ast.Expr_propagate a | Ast.Expr_unwrap_optional a -> expr_opaque a
    | Ast.Expr_list elems -> List.exists expr_opaque elems
    | Ast.Expr_vec (_, elems) -> List.exists expr_opaque elems
    | Ast.Expr_record (_, fields) ->
        List.exists (fun (_, fe) -> expr_opaque fe) fields
    | Ast.Expr_block b | Ast.Expr_unsafe b | Ast.Expr_comptime b ->
        block_opaque b
    | Ast.Expr_if ife -> (
        expr_opaque ife.if_cond || block_opaque ife.if_then
        ||
        match ife.if_else with
        | Some (Ast.Else_block b) -> block_opaque b
        | Some (Ast.Else_if e) -> expr_opaque e
        | None -> false)
    | Ast.Expr_switch (scrut, arms) ->
        expr_opaque scrut
        || List.exists
             (fun (arm : Ast.arm) ->
               Option.value ~default:false
                 (Option.map expr_opaque arm.arm_guard)
               || block_opaque arm.arm_body)
             arms
    | Ast.Expr_while (_, cond, _, body) -> expr_opaque cond || block_opaque body
    | Ast.Expr_name [ id ] -> List.mem id.name mutable_globals
    | Ast.Expr_name _ | Ast.Expr_literal _ | Ast.Expr_dot_shorthand _
    | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_type _ | Ast.Expr_invalid
      ->
        false
  and block_opaque (b : Ast.block) = List.exists stmt_opaque b.bstmts
  and stmt_opaque (s : Ast.stmt) =
    match s.sdesc with
    | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> expr_opaque e
    | Ast.Stmt_assign (target, _, e) -> (
        expr_opaque e
        ||
        match target with
        | Ast.Target_expr te -> expr_opaque te
        | Ast.Target_pattern _ -> false)
    | Ast.Stmt_return e | Ast.Stmt_break (_, e) ->
        Option.value ~default:false (Option.map expr_opaque e)
    | Ast.Stmt_for (_, _, iter, body) -> expr_opaque iter || block_opaque body
    | Ast.Stmt_decl item -> (
        match item.idesc with
        | Ast.Item_binding b ->
            Option.value ~default:false (Option.map expr_opaque b.binit)
        | _ -> true)
    | Ast.Stmt_continue _ | Ast.Stmt_invalid -> false
  in
  not (block_opaque blk)

let ty_simple_name (ty : Ast.ty) =
  match ty.tdesc with Ast.Ty_name [ id ] -> Some id.name | _ -> None

(* Annotation that only repeats what the initializer already says:
   a literal of the default type, a same-type cast, or a name already
   annotated with that type. Width-pinning annotations stay quiet. *)
let redundant_annotation ~ty_of_name (ty : Ast.ty) (init : Ast.expr) =
  match ty_simple_name ty with
  | None -> false
  | Some name -> (
      match init.edesc with
      | Ast.Expr_literal lit ->
          (name = "i32" && lit.lkind = Ast.Lit_int)
          || (name = "f64" && lit.lkind = Ast.Lit_float)
          || (name = "bool" && lit.lkind = Ast.Lit_bool)
          || name = "str"
             && (lit.lkind = Ast.Lit_string || lit.lkind = Ast.Lit_raw_string)
      | Ast.Expr_unary (Ast.Neg, { Ast.edesc = Ast.Expr_literal lit; _ }) ->
          (name = "i32" && lit.lkind = Ast.Lit_int)
          || (name = "f64" && lit.lkind = Ast.Lit_float)
      | Ast.Expr_call ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, [ _ ]) ->
          id.name = name
      | Ast.Expr_name [ id ] -> ty_of_name id.name = Some name
      | _ -> false)

let check_switch_arms (warn : warn_fn) arms =
  let seen = ref [] in
  List.iter
    (fun (arm : Ast.arm) ->
      (match arm.arm_pat with
      | Some pat when arm.arm_guard = None -> (
          match Driver_lint_scan.range_interval pat with
          | Some (lo, hi) ->
              if List.exists (fun (a, b) -> a <= lo && hi <= b) !seen then
                warn "W0008" arm.arm_span
                  "this switch arm can never match: an earlier arm already \
                   covers every value it matches";
              seen := (lo, hi) :: !seen
          | None -> ())
      | Some _ | None -> ());
      if List.length arm.arm_body.bstmts >= 2 then
        List.iter
          (fun (other : Ast.arm) ->
            if
              other.arm_span <> arm.arm_span
              && List.length other.arm_body.bstmts >= 2
              && Driver_lint_scan.block_text other.arm_body
                 = Driver_lint_scan.block_text arm.arm_body
              && other.arm_span.Span.start_off < arm.arm_span.Span.start_off
            then
              warn "W0007" arm.arm_span
                "this switch arm does the same thing as an earlier arm; merge \
                 them or fix one")
          arms)
    arms

let check_loop_progress (warn : warn_fn) cond body =
  let vars = Driver_lint_scan.expr_reads cond in
  if
    vars <> []
    && Driver_lint_scan.constant_condition cond = None
    && (not (Driver_lint_scan.expr_has_call cond))
    && (not (Driver_lint_scan.block_has_call body))
    && not (Driver_lint_scan.block_has_exit body)
  then
    let writes = Driver_lint_scan.block_writes body in
    if List.for_all (fun v -> not (List.mem v writes)) vars then
      warn "W0010" cond.espan
        (Printf.sprintf
           "this loop cannot make progress: nothing in the body changes `%s`, \
            and there is no `break`, `return`, or call that could end it"
           (String.concat "`, `" vars))

let check_dead_stores (warn : warn_fn) (blk : Ast.block) =
  let state = ref [] in
  let mark reads =
    state :=
      List.map
        (fun (name, span, read) -> (name, span, read || List.mem name reads))
        !state
  in
  let write name span =
    (match List.find_opt (fun (n, _, _) -> n = name) !state with
    | Some (_, prev_span, false) when not (String.starts_with ~prefix:"_" name)
      ->
        warn "W0004" prev_span
          (Printf.sprintf
             "the value assigned to `%s` here is overwritten before it is ever \
              read"
             name)
    | Some _ | None -> ());
    state :=
      (name, span, false) :: List.filter (fun (n, _, _) -> n <> name) !state
  in
  List.iter
    (fun (s : Ast.stmt) ->
      match s.sdesc with
      | Ast.Stmt_decl item -> (
          match item.idesc with
          | Ast.Item_binding b -> (
              Option.iter
                (fun e -> mark (Driver_lint_scan.expr_reads e))
                b.binit;
              match (b.bpattern.pat_desc, b.binit) with
              | Ast.Pat_name id, Some _ -> write id.name id.nspan
              | Ast.Pat_name _, None -> ()
              | _ -> state := [])
          | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
          | Ast.Item_type_alias _ | Ast.Item_test _ | Ast.Item_comptime _
          | Ast.Item_invalid ->
              state := [])
      | Ast.Stmt_assign (target, op, e) -> (
          mark (Driver_lint_scan.expr_reads e);
          match target with
          | Ast.Target_expr { Ast.edesc = Ast.Expr_name [ id ]; _ } ->
              if op <> Ast.Assign then mark [ id.name ];
              write id.name id.nspan
          | Ast.Target_expr te ->
              mark (Driver_lint_scan.expr_reads te);
              state := []
          | Ast.Target_pattern _ -> state := [])
      | Ast.Stmt_expr e -> (
          mark (Driver_lint_scan.expr_reads e);
          match e.edesc with
          | Ast.Expr_if _ | Ast.Expr_switch _ | Ast.Expr_while _
          | Ast.Expr_block _ | Ast.Expr_closure _ ->
              state := []
          | _ -> ())
      | Ast.Stmt_return e | Ast.Stmt_break (_, e) ->
          Option.iter (fun e -> mark (Driver_lint_scan.expr_reads e)) e;
          state := []
      | Ast.Stmt_defer e | Ast.Stmt_errdefer e ->
          mark (Driver_lint_scan.expr_reads e)
      | Ast.Stmt_for (_, _, iter, _) ->
          mark (Driver_lint_scan.expr_reads iter);
          state := []
      | Ast.Stmt_continue _ | Ast.Stmt_invalid -> state := [])
    blk.bstmts
