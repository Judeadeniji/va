open Va_base
module Ast = Va_syntax.Ast

let rec int_literal (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_literal lit when lit.lkind = Ast.Lit_int ->
      let text = String.concat "" (String.split_on_char '_' lit.ltext) in
      int_of_string_opt text
  | Ast.Expr_unary (Ast.Neg, inner) ->
      Option.map (fun n -> -n) (int_literal inner)
  | _ -> None

let bool_literal (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_literal lit when lit.lkind = Ast.Lit_bool ->
      if lit.ltext = "true" then Some true
      else if lit.ltext = "false" then Some false
      else None
  | _ -> None

let constant_condition (e : Ast.expr) =
  match bool_literal e with
  | Some b -> Some b
  | None -> (
      match e.edesc with
      | Ast.Expr_binary (op, a, b) -> (
          match (int_literal a, int_literal b) with
          | Some x, Some y -> (
              match op with
              | Ast.Eq -> Some (x = y)
              | Ast.Not_eq -> Some (x <> y)
              | Ast.Lt -> Some (x < y)
              | Ast.Le -> Some (x <= y)
              | Ast.Gt -> Some (x > y)
              | Ast.Ge -> Some (x >= y)
              | _ -> None)
          | _ -> (
              match (bool_literal a, bool_literal b) with
              | Some x, Some y -> (
                  match op with
                  | Ast.Eq -> Some (x = y)
                  | Ast.Not_eq -> Some (x <> y)
                  | Ast.And -> Some (x && y)
                  | Ast.Or -> Some (x || y)
                  | _ -> None)
              | _ -> None))
      | Ast.Expr_unary (Ast.Not, inner) -> Option.map not (bool_literal inner)
      | _ -> None)

(* [x != null] / [x == null] as (name, is_not_null_test). *)
let null_test (e : Ast.expr) =
  let name_of = function
    | { Ast.edesc = Ast.Expr_name [ id ]; _ } -> Some id.name
    | _ -> None
  in
  match e.edesc with
  | Ast.Expr_binary (Ast.Not_eq, a, { Ast.edesc = Ast.Expr_null; _ }) ->
      Option.map (fun n -> (n, true)) (name_of a)
  | Ast.Expr_binary (Ast.Not_eq, { Ast.edesc = Ast.Expr_null; _ }, b) ->
      Option.map (fun n -> (n, true)) (name_of b)
  | Ast.Expr_binary (Ast.Eq, a, { Ast.edesc = Ast.Expr_null; _ }) ->
      Option.map (fun n -> (n, false)) (name_of a)
  | Ast.Expr_binary (Ast.Eq, { Ast.edesc = Ast.Expr_null; _ }, b) ->
      Option.map (fun n -> (n, false)) (name_of b)
  | _ -> None

let block_text (blk : Ast.block) =
  String.concat "\n" (List.map Va_syntax.Ast_pp.stmt_to_string blk.bstmts)

(* Named fmt captures [{name}] / [{name:spec}] inside a string literal
   read the local [name]; they are not written as expressions. *)
let capture_names (lit : Ast.literal) =
  match lit.lkind with
  | Ast.Lit_string | Ast.Lit_raw_string | Ast.Lit_fenced_string ->
      let text = lit.ltext in
      let n = String.length text in
      let names = ref [] in
      let is_ident c =
        (c >= 'a' && c <= 'z')
        || (c >= 'A' && c <= 'Z')
        || (c >= '0' && c <= '9')
        || c = '_'
      in
      let rec scan i =
        if i < n then
          if text.[i] = '{' && i + 1 < n && text.[i + 1] = '{' then scan (i + 2)
          else if text.[i] = '{' then (
            let j = ref (i + 1) in
            while !j < n && is_ident text.[!j] do
              incr j
            done;
            (if !j > i + 1 && !j < n && (text.[!j] = '}' || text.[!j] = ':')
             then
               let name = String.sub text (i + 1) (!j - i - 1) in
               if int_of_string_opt name = None then names := name :: !names);
            scan (!j + 1))
          else scan (i + 1)
      in
      scan 0;
      List.rev !names
  | Ast.Lit_int | Ast.Lit_float | Ast.Lit_char | Ast.Lit_bool -> []

(* Names read by an expression, for dead-store and loop-progress. *)
let rec expr_reads (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_name (id :: _) -> [ id.name ]
  | Ast.Expr_name [] -> []
  | Ast.Expr_binary (_, a, b) -> expr_reads a @ expr_reads b
  | Ast.Expr_unary (_, a) -> expr_reads a
  | Ast.Expr_call (callee, args) ->
      expr_reads callee
      @ List.concat_map (fun (a : Ast.arg) -> expr_reads a.arg_expr) args
  | Ast.Expr_field (base, _) | Ast.Expr_tuple_index (base, _) -> expr_reads base
  | Ast.Expr_index (base, index) -> expr_reads base @ expr_reads index
  | Ast.Expr_slice (base, lo, hi, _) ->
      expr_reads base
      @ Option.value ~default:[] (Option.map expr_reads lo)
      @ Option.value ~default:[] (Option.map expr_reads hi)
  | Ast.Expr_range (lo, hi, _) ->
      Option.value ~default:[] (Option.map expr_reads lo)
      @ Option.value ~default:[] (Option.map expr_reads hi)
  | Ast.Expr_propagate a | Ast.Expr_unwrap_optional a -> expr_reads a
  | Ast.Expr_list elems -> List.concat_map expr_reads elems
  | Ast.Expr_vec (_, elems) -> List.concat_map expr_reads elems
  | Ast.Expr_record (_, fields) ->
      List.concat_map (fun (_, fe) -> expr_reads fe) fields
  | Ast.Expr_intrinsic (_, args) -> List.concat_map expr_reads args
  | Ast.Expr_asm (_, operands) ->
      List.concat_map (fun (oe, _) -> expr_reads oe) operands
  | Ast.Expr_literal lit -> capture_names lit
  | Ast.Expr_block _ | Ast.Expr_if _ | Ast.Expr_switch _ | Ast.Expr_while _
  | Ast.Expr_closure _ | Ast.Expr_type _ | Ast.Expr_unsafe _
  | Ast.Expr_comptime _ | Ast.Expr_dot_shorthand _ | Ast.Expr_null
  | Ast.Expr_unreachable | Ast.Expr_invalid ->
      []

let rec block_has_call (blk : Ast.block) = List.exists stmt_has_call blk.bstmts

and stmt_has_call (s : Ast.stmt) =
  match s.sdesc with
  | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> expr_has_call e
  | Ast.Stmt_assign (_, _, e) -> expr_has_call e
  | Ast.Stmt_return e | Ast.Stmt_break (_, e) ->
      Option.value ~default:false (Option.map expr_has_call e)
  | Ast.Stmt_for (_, _, iter, body) -> expr_has_call iter || block_has_call body
  | Ast.Stmt_decl _ | Ast.Stmt_continue _ | Ast.Stmt_invalid -> false

and expr_has_call (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_call _ | Ast.Expr_intrinsic _ | Ast.Expr_asm _ | Ast.Expr_closure _
  | Ast.Expr_unsafe _ | Ast.Expr_comptime _ ->
      true
  | Ast.Expr_binary (_, a, b) -> expr_has_call a || expr_has_call b
  | Ast.Expr_unary (_, a) -> expr_has_call a
  | Ast.Expr_field (base, _) | Ast.Expr_tuple_index (base, _) ->
      expr_has_call base
  | Ast.Expr_index (base, index) -> expr_has_call base || expr_has_call index
  | Ast.Expr_slice (base, lo, hi, _) ->
      expr_has_call base
      || Option.value ~default:false (Option.map expr_has_call lo)
      || Option.value ~default:false (Option.map expr_has_call hi)
  | Ast.Expr_range (lo, hi, _) ->
      Option.value ~default:false (Option.map expr_has_call lo)
      || Option.value ~default:false (Option.map expr_has_call hi)
  | Ast.Expr_propagate a | Ast.Expr_unwrap_optional a -> expr_has_call a
  | Ast.Expr_list elems -> List.exists expr_has_call elems
  | Ast.Expr_vec (_, elems) -> List.exists expr_has_call elems
  | Ast.Expr_record (_, fields) ->
      List.exists (fun (_, fe) -> expr_has_call fe) fields
  | Ast.Expr_block blk -> block_has_call blk
  | Ast.Expr_if ife -> (
      expr_has_call ife.if_cond || block_has_call ife.if_then
      ||
      match ife.if_else with
      | Some (Ast.Else_block b) -> block_has_call b
      | Some (Ast.Else_if e) -> expr_has_call e
      | None -> false)
  | Ast.Expr_switch (scrut, arms) ->
      expr_has_call scrut
      || List.exists (fun (arm : Ast.arm) -> block_has_call arm.arm_body) arms
  | Ast.Expr_while (_, cond, _, body) ->
      expr_has_call cond || block_has_call body
  | Ast.Expr_name _ | Ast.Expr_literal _ | Ast.Expr_dot_shorthand _
  | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_type _ | Ast.Expr_invalid ->
      false

let rec block_writes (blk : Ast.block) = List.concat_map stmt_writes blk.bstmts

and stmt_writes (s : Ast.stmt) =
  match s.sdesc with
  | Ast.Stmt_assign (target, _, _) -> (
      match target with
      | Ast.Target_expr { Ast.edesc = Ast.Expr_name [ id ]; _ } -> [ id.name ]
      | Ast.Target_expr { Ast.edesc = Ast.Expr_field (base, _); _ } ->
          expr_reads base
      | Ast.Target_expr { Ast.edesc = Ast.Expr_index (base, _); _ } ->
          expr_reads base
      | Ast.Target_expr _ | Ast.Target_pattern _ -> [])
  | Ast.Stmt_expr e -> expr_writes e
  | Ast.Stmt_for (_, _, _, body) -> block_writes body
  | Ast.Stmt_decl _ | Ast.Stmt_return _ | Ast.Stmt_break _ | Ast.Stmt_continue _
  | Ast.Stmt_defer _ | Ast.Stmt_errdefer _ | Ast.Stmt_invalid ->
      []

and expr_writes (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_block blk | Ast.Expr_unsafe blk | Ast.Expr_comptime blk ->
      block_writes blk
  | Ast.Expr_if ife -> (
      block_writes ife.if_then
      @
      match ife.if_else with
      | Some (Ast.Else_block b) -> block_writes b
      | Some (Ast.Else_if e) -> expr_writes e
      | None -> [])
  | Ast.Expr_switch (_, arms) ->
      List.concat_map (fun (arm : Ast.arm) -> block_writes arm.arm_body) arms
  | Ast.Expr_while (_, _, _, body) -> block_writes body
  | Ast.Expr_binary _ | Ast.Expr_unary _ | Ast.Expr_call _ | Ast.Expr_field _
  | Ast.Expr_index _ | Ast.Expr_slice _ | Ast.Expr_range _
  | Ast.Expr_propagate _ | Ast.Expr_unwrap_optional _ | Ast.Expr_list _
  | Ast.Expr_vec _ | Ast.Expr_record _ | Ast.Expr_closure _
  | Ast.Expr_intrinsic _ | Ast.Expr_type _ | Ast.Expr_asm _ | Ast.Expr_name _
  | Ast.Expr_literal _ | Ast.Expr_dot_shorthand _ | Ast.Expr_tuple_index _
  | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_invalid ->
      []

let block_has_exit (blk : Ast.block) =
  let rec stmt_exit (s : Ast.stmt) =
    match s.sdesc with
    | Ast.Stmt_break _ | Ast.Stmt_return _ -> true
    | Ast.Stmt_expr e -> expr_exit e
    | Ast.Stmt_for (_, _, _, _) -> false
    | Ast.Stmt_decl _ | Ast.Stmt_assign _ | Ast.Stmt_continue _
    | Ast.Stmt_defer _ | Ast.Stmt_errdefer _ | Ast.Stmt_invalid ->
        false
  and expr_exit (e : Ast.expr) =
    match e.edesc with
    | Ast.Expr_block blk | Ast.Expr_unsafe blk | Ast.Expr_comptime blk ->
        List.exists stmt_exit blk.bstmts
    | Ast.Expr_if ife -> (
        List.exists stmt_exit ife.if_then.bstmts
        ||
        match ife.if_else with
        | Some (Ast.Else_block b) -> List.exists stmt_exit b.bstmts
        | Some (Ast.Else_if e) -> expr_exit e
        | None -> false)
    | Ast.Expr_switch (_, arms) ->
        List.exists
          (fun (arm : Ast.arm) -> List.exists stmt_exit arm.arm_body.bstmts)
          arms
    | Ast.Expr_binary _ | Ast.Expr_unary _ | Ast.Expr_call _ | Ast.Expr_field _
    | Ast.Expr_index _ | Ast.Expr_slice _ | Ast.Expr_range _
    | Ast.Expr_propagate _ | Ast.Expr_unwrap_optional _ | Ast.Expr_list _
    | Ast.Expr_vec _ | Ast.Expr_record _ | Ast.Expr_while _ | Ast.Expr_closure _
    | Ast.Expr_intrinsic _ | Ast.Expr_type _ | Ast.Expr_asm _ | Ast.Expr_name _
    | Ast.Expr_literal _ | Ast.Expr_dot_shorthand _ | Ast.Expr_tuple_index _
    | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_invalid ->
        false
  in
  List.exists stmt_exit blk.bstmts

let range_interval (pat : Ast.pattern) =
  match pat.pat_desc with
  | Ast.Pat_range (lo, hi, inclusive) -> (
      match (int_literal lo, int_literal hi) with
      | Some a, Some b -> Some (a, if inclusive then b else b - 1)
      | _ -> None)
  | Ast.Pat_literal lit when lit.lkind = Ast.Lit_int ->
      Option.map (fun n -> (n, n)) (int_of_string_opt lit.ltext)
  | _ -> None

type warn_fn =
  ?fix:Va_base.Diagnostic.fix -> string -> Va_base.Span.t -> string -> unit

let rec declare_pattern declare (pat : Ast.pattern) =
  match pat.pat_desc with
  | Ast.Pat_name id -> declare id
  | Ast.Pat_tuple pats -> List.iter (declare_pattern declare) pats
  | Ast.Pat_record (_, fields) ->
      List.iter
        (fun (field, sub) ->
          match sub with
          | Some p -> declare_pattern declare p
          | None -> declare field)
        fields
  | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
  | Ast.Pat_type _ | Ast.Pat_invalid ->
      ()

let rec walk_ty mark walk_expr (ty : Ast.ty) =
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> mark id.name
  | Ast.Ty_name _ -> ()
  | Ast.Ty_optional t
  | Ast.Ty_pointer t
  | Ast.Ty_many_pointer t
  | Ast.Ty_slice (_, t)
  | Ast.Ty_sentinel_pointer (_, t) ->
      walk_ty mark walk_expr t
  | Ast.Ty_array (len, t) ->
      walk_expr len;
      walk_ty mark walk_expr t
  | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.iter (walk_ty mark walk_expr) ts
  | Ast.Ty_record fields ->
      List.iter (fun (f : Ast.field) -> walk_ty mark walk_expr f.fty) fields
  | Ast.Ty_fn sig_ -> walk_sig mark walk_expr sig_
  | Ast.Ty_applied ([ id ], args) ->
      mark id.name;
      List.iter (walk_ty mark walk_expr) args
  | Ast.Ty_applied (_, args) -> List.iter (walk_ty mark walk_expr) args
  | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid -> ()

and walk_sig mark walk_expr (sig_ : Ast.fn_sig) =
  List.iter
    (fun (p : Ast.param) -> Option.iter (walk_ty mark walk_expr) p.pty)
    sig_.params;
  Option.iter (walk_ty mark walk_expr) sig_.ret

let check_condition (warn : warn_fn) narrowed kind (cond : Ast.expr) =
  (match constant_condition cond with
  | Some value when not (kind = "while" && value) ->
      warn "W0005" cond.espan
        (Printf.sprintf
           "this %s condition is always %s; remove the condition or fix it" kind
           (if value then "true" else "false"))
  | Some _ | None -> ());
  match null_test cond with
  | Some (name, is_not_null) -> (
      match List.assoc_opt name narrowed with
      | Some known when known = is_not_null ->
          warn "W0005" cond.espan
            (Printf.sprintf
               "`%s` is already known to be %s here, so this check is redundant"
               name
               (if known then "non-null" else "null"))
      | Some _ ->
          warn "W0005" cond.espan
            (Printf.sprintf
               "`%s` is already known to be %s here, so this check can never \
                hold"
               name
               (if is_not_null then "null" else "non-null"))
      | None -> ())
  | None -> ()
