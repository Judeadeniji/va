module Ast = Va_syntax.Ast

(** Values and scoped environment for the compile-time evaluator. *)

type value =
  | VInt of int64
  | VFloat of float
  | VBool of bool
  | VStr of string
  | VArray of value list
  | VVec of string option * value list
      (** A vector value: lane type name ([i8], [f32], [bool], ...) when known,
          so lane overflow, saturating clamps, shift limits, and f32 rounding
          are checked at the lane width, plus the lanes. *)
  | VRecord of string option * (string * value) list

exception Fail

open Typeck_comptime_arith

(* Internal value: integers carry their declared width (from a cast, a
   typed binding, a parameter, or a return type) so arithmetic is checked
   at that width. The public [value] strips the width. *)
type ivalue =
  | IInt of int64 * string option
  | IFloat of float
  | IBool of bool
  | IStr of string
  | IArray of ivalue list
  | IVec of string option * ivalue list
  | IRecord of string option * (string * ivalue) list

exception Return of ivalue
exception Break of ivalue option
exception Continue

let rec of_value = function
  | VInt n -> IInt (n, None)
  | VFloat f -> IFloat f
  | VBool b -> IBool b
  | VStr s -> IStr s
  | VArray elems -> IArray (List.map of_value elems)
  | VVec (lane, elems) -> IVec (lane, List.map of_value elems)
  | VRecord (name, fields) ->
      IRecord (name, List.map (fun (n, v) -> (n, of_value v)) fields)

let rec to_value = function
  | IInt (n, _) -> VInt n
  | IFloat f -> VFloat f
  | IBool b -> VBool b
  | IStr s -> VStr s
  | IArray elems -> VArray (List.map to_value elems)
  | IVec (lane, elems) -> VVec (lane, List.map to_value elems)
  | IRecord (name, fields) ->
      VRecord (name, List.map (fun (n, v) -> (n, to_value v)) fields)

(* Scoped environment: bindings record their block depth so a name bound
   in a nested block does not leak into the enclosing block, while
   assignment to an outer name still updates it. *)
type env = { entries : (string * ivalue * int) list ref; depth : int ref }

let make_env () = { entries = ref []; depth = ref 0 }

let env_lookup env name =
  List.find_map
    (fun (n, v, _) -> if n = name then Some v else None)
    !(env.entries)

let env_bind env name value =
  env.entries := (name, value, !(env.depth)) :: !(env.entries)

(* Assignment only updates an existing binding: bare [x = 2] is
   reassignment, never a declaration, at compile time too. *)
let env_assign env name value =
  let rec go = function
    | [] ->
        fail_msg
          ("`" ^ name ^ "` has not been declared. Write `const " ^ name
         ^ " = ...` for a value that never changes, or `var " ^ name
         ^ " = ...` if it changes")
    | (n, _, d) :: rest when n = name -> (n, value, d) :: rest
    | entry :: rest -> entry :: go rest
  in
  env.entries := go !(env.entries)

let int_literal text =
  let t = String.concat "" (String.split_on_char '_' text) in
  try
    if String.length t > 2 && t.[0] = '0' && (t.[1] = 'x' || t.[1] = 'X') then
      Some (Int64.of_string t)
    else if String.length t > 2 && t.[0] = '0' && (t.[1] = 'b' || t.[1] = 'B')
    then Some (Int64.of_string ("0b" ^ String.sub t 2 (String.length t - 2)))
    else if String.length t > 2 && t.[0] = '0' && (t.[1] = 'o' || t.[1] = 'O')
    then Some (Int64.of_string ("0o" ^ String.sub t 2 (String.length t - 2)))
    else Some (Int64.of_string t)
  with _ -> None

(* Decode string escapes exactly as codegen does, so comptime length,
   indexing, and equality see the same bytes as runtime. *)
let decode_escapes s =
  let buf = Buffer.create (String.length s) in
  let i = ref 0 in
  while !i < String.length s do
    if s.[!i] = '\\' && !i + 1 < String.length s then (
      (match s.[!i + 1] with
      | 'n' -> Buffer.add_char buf '\n'
      | 't' -> Buffer.add_char buf '\t'
      | 'r' -> Buffer.add_char buf '\r'
      | '0' -> Buffer.add_char buf '\000'
      | '\\' -> Buffer.add_char buf '\\'
      | '"' -> Buffer.add_char buf '"'
      | '\'' -> Buffer.add_char buf '\''
      | 'x' when !i + 3 < String.length s ->
          let hex = String.sub s (!i + 2) 2 in
          (match int_of_string_opt ("0x" ^ hex) with
          | Some n -> Buffer.add_char buf (Char.chr (n land 0xff))
          | None -> Buffer.add_string buf "\\x");
          i := !i + 2
      | 'u' when !i + 2 < String.length s && s.[!i + 2] = '{' -> (
          match String.index_from_opt s (!i + 3) '}' with
          | Some close ->
              let hex = String.sub s (!i + 3) (close - !i - 3) in
              (match int_of_string_opt ("0x" ^ hex) with
              | Some n when Uchar.is_valid n && not (n >= 0xd800 && n <= 0xdfff)
                ->
                  Buffer.add_utf_8_uchar buf (Uchar.of_int n)
              | _ -> ());
              i := close - !i - 1
          | None -> Buffer.add_char buf 'u')
      | c -> Buffer.add_char buf c);
      i := !i + 2)
    else (
      Buffer.add_char buf s.[!i];
      incr i)
  done;
  Buffer.contents buf

let char_literal_value text =
  let n = String.length text in
  if n < 3 || text.[0] <> '\'' || text.[n - 1] <> '\'' then None
  else
    let inner = String.sub text 1 (n - 2) in
    let decoded = decode_escapes inner in
    if String.length decoded = 0 then None
    else
      (* First UTF-8 code point. *)
      let b0 = Char.code decoded.[0] in
      if b0 < 0x80 then Some (Int64.of_int b0)
      else
        let rec go i acc =
          if i >= String.length decoded then acc
          else go (i + 1) ((acc lsl 6) lor (Char.code decoded.[i] land 0x3f))
        in
        let lead_mask =
          if b0 >= 0xf0 then 0x07 else if b0 >= 0xe0 then 0x0f else 0x1f
        in
        Some (Int64.of_int (go 1 (b0 land lead_mask)))

let is_lane_name name =
  int_range_of_name name <> None
  || name = "f32" || name = "f64" || name = "bool"

let width_of_ast_ty (ty : Ast.ty option) =
  match ty with
  | Some { Ast.tdesc = Ast.Ty_name [ id ]; _ }
    when int_range_of_name id.name <> None ->
      Some id.name
  | Some
      {
        Ast.tdesc =
          Ast.Ty_applied
            ([ vec_id ], [ { Ast.tdesc = Ast.Ty_name [ lane ]; _ }; _ ]);
        _;
      }
    when vec_id.name = "vec" && is_lane_name lane.name ->
      (* A vector binding's width is its lane width. *)
      Some lane.name
  | _ -> None

(* Round to f32 precision, so a comptime vec(f32, N) operation rounds
   exactly where the runtime lane operation rounds. *)
let round_f32 f = Int32.float_of_bits (Int32.bits_of_float f)

(* Tag one lane value with its lane type: integer lanes are range
   checked and carry the width, f32 lanes are rounded. *)
let tag_lane lane value =
  match (lane, value) with
  | Some w, IInt (n, _) when int_range_of_name w <> None ->
      IInt (check_in_width w n, Some w)
  | Some "f32", IFloat f -> IFloat (round_f32 f)
  | Some "f32", IInt (n, _) -> IFloat (round_f32 (Int64.to_float n))
  | Some "f64", IInt (n, _) -> IFloat (Int64.to_float n)
  | _ -> value

let tag_width width value =
  match (width, value) with
  | Some w, IInt (n, _) -> IInt (check_in_width w n, Some w)
  | Some w, IVec (_, elems) when is_lane_name w ->
      IVec (Some w, List.map (tag_lane (Some w)) elems)
  | _ -> value

(* Width-checked integer binary operation. Checked ops fail where the
   runtime operation would panic; wrapping ops wrap at the width and
   saturating ops clamp at the width. *)
let int_binary op (x, wx) (y, wy) =
  let width = common_width wx wy in
  let checked r =
    IInt ((match width with Some w -> check_in_width w r | None -> r), width)
  in
  let wrapped r =
    IInt ((match width with Some w -> wrap_in_width w r | None -> r), width)
  in
  let saturated r =
    IInt ((match width with Some w -> clamp_in_width w r | None -> r), width)
  in
  match op with
  | Ast.Add -> checked (checked_add x y)
  | Ast.Add_wrap -> wrapped (Int64.add x y)
  | Ast.Add_sat -> saturated (saturate_add x y)
  | Ast.Sub -> checked (checked_sub x y)
  | Ast.Sub_wrap -> wrapped (Int64.sub x y)
  | Ast.Sub_sat -> saturated (saturate_sub x y)
  | Ast.Mul -> checked (checked_mul x y)
  | Ast.Mul_wrap -> wrapped (Int64.mul x y)
  | Ast.Mul_sat -> saturated (saturate_mul x y)
  | Ast.Div -> checked (checked_div x y)
  | Ast.Rem ->
      (* Narrow widths: MIN % -1 fails at the width's minimum too,
         where the runtime operation panics. *)
      (match width with
      | Some w when y = -1L -> (
          match int_range_of_name w with
          | Some (lo, _) when lo < 0L && x = lo ->
              fail_msg "integer overflow in compile-time remainder"
          | _ -> ())
      | _ -> ());
      checked (checked_rem x y)
  | Ast.Bit_and -> wrapped (Int64.logand x y)
  | Ast.Bit_or -> wrapped (Int64.logor x y)
  | Ast.Bit_xor -> wrapped (Int64.logxor x y)
  | Ast.Shl ->
      let limit =
        match wx with
        | Some w -> (
            match width_bits w with
            | Some bits -> Int64.of_int bits
            | None -> 64L)
        | None -> 64L
      in
      if y < 0L || y >= limit then
        fail_msg
          ("shift count " ^ Int64.to_string y
         ^ " is out of range at compile time for "
          ^ Option.value wx ~default:"this integer type")
      else checked (checked_shift `Shl x y)
  | Ast.Shr ->
      let limit =
        match wx with
        | Some w -> (
            match width_bits w with
            | Some bits -> Int64.of_int bits
            | None -> 64L)
        | None -> 64L
      in
      if y < 0L || y >= limit then
        fail_msg
          ("shift count " ^ Int64.to_string y
         ^ " is out of range at compile time for "
          ^ Option.value wx ~default:"this integer type")
      else IInt (checked_shift `Shr x y, wx)
  | Ast.Eq -> IBool (x = y)
  | Ast.Not_eq -> IBool (x <> y)
  | Ast.Lt -> IBool (x < y)
  | Ast.Le -> IBool (x <= y)
  | Ast.Gt -> IBool (x > y)
  | Ast.Ge -> IBool (x >= y)
  | Ast.And | Ast.Or | Ast.Is_type -> raise Fail

let rec bind_pattern env (pat : Ast.pattern) value =
  match (pat.pat_desc, value) with
  | Ast.Pat_name id, v -> env_bind env id.name v
  | Ast.Pat_tuple pats, IArray elems when List.length pats = List.length elems
    ->
      List.iter2 (bind_pattern env) pats elems
  | Ast.Pat_record (_, fields), IRecord (_, values) ->
      List.iter
        (fun (id, sub) ->
          match List.assoc_opt id.Ast.name values with
          | Some v -> (
              match sub with
              | Some p -> bind_pattern env p v
              | None -> env_bind env id.name v)
          | None -> raise Fail)
        fields
  | Ast.Pat_wildcard, _ -> ()
  | _ -> raise Fail

let env_depth env = !(env.depth)
let env_set_depth env d = env.depth := d

let env_restore env outer_depth =
  env.entries := List.filter (fun (_, _, d) -> d <= outer_depth) !(env.entries);
  env.depth := outer_depth

(* Named arguments bind by parameter name; positional arguments fill the
   remaining parameters in order, and any extras go to the rest
   parameter. [evaluated] is in written order. *)
let bind_call_args env' (sig_ : Ast.fn_sig) evaluated =
  let fixed, rest_params =
    List.partition
      (fun (p : Ast.param) -> not p.prest)
      (List.filter
         (fun (p : Ast.param) -> p.pdesc <> Ast.Param_variadic)
         sig_.params)
  in
  let named =
    List.filter_map
      (fun ((a : Ast.arg), v) ->
        Option.map (fun id -> (id.Ast.name, v)) a.arg_name)
      evaluated
  in
  let positional =
    List.filter_map
      (fun ((a : Ast.arg), v) ->
        if a.arg_name = None then Some (a, v) else None)
      evaluated
  in
  let remaining =
    List.filter
      (fun (p : Ast.param) ->
        match p.pdesc with
        | Ast.Param_name pid -> not (List.mem_assoc pid.name named)
        | Ast.Param_pattern _ | Ast.Param_variadic -> true)
      fixed
  in
  let rec assign_positional params values =
    match (params, values) with
    | [], _ -> ([], values)
    | p :: prest, v :: vrest ->
        let assigned, leftover = assign_positional prest vrest in
        ((p, v) :: assigned, leftover)
    | _ :: _, [] -> raise Fail
  in
  let positional_assigned, leftover = assign_positional remaining positional in
  let bind_param (p : Ast.param) value =
    let value = tag_width (width_of_ast_ty p.pty) value in
    match p.pdesc with
    | Ast.Param_name pid -> env_bind env' pid.name value
    | Ast.Param_pattern pat -> bind_pattern env' pat value
    | Ast.Param_variadic -> raise Fail
  in
  List.iter
    (fun (p : Ast.param) ->
      match p.pdesc with
      | Ast.Param_name pid -> (
          match List.assoc_opt pid.name named with
          | Some v -> bind_param p v
          | None -> ())
      | Ast.Param_pattern _ | Ast.Param_variadic -> ())
    fixed;
  List.iter (fun (p, (_, v)) -> bind_param p v) positional_assigned;
  match rest_params with
  | [ p ] ->
      let rest_values =
        match leftover with
        | [ (a, IArray elems) ] when a.Ast.arg_spread -> elems
        | _ -> List.map snd leftover
      in
      bind_param p (IArray rest_values)
  | [] -> if leftover <> [] then raise Fail
  | _ -> raise Fail

(* Single names read by an expression, for detecting runtime locals that
   shadow a comptime const of the same name. *)
let free_names (root : Ast.expr) : string list =
  let acc = ref [] in
  let rec expr (e : Ast.expr) =
    match e.edesc with
    | Ast.Expr_name [ id ] -> acc := id.name :: !acc
    | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_name _
    | Ast.Expr_dot_shorthand _ | Ast.Expr_type _ | Ast.Expr_invalid
    | Ast.Expr_unreachable ->
        ()
    | Ast.Expr_unary (_, a) -> expr a
    | Ast.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | Ast.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | Ast.Expr_call (callee, args) ->
        expr callee;
        List.iter (fun (a : Ast.arg) -> expr a.arg_expr) args
    | Ast.Expr_field (recv, _)
    | Ast.Expr_tuple_index (recv, _)
    | Ast.Expr_propagate recv
    | Ast.Expr_unwrap_optional recv ->
        expr recv
    | Ast.Expr_index (recv, idx) ->
        expr recv;
        expr idx
    | Ast.Expr_slice (recv, lo, hi, _) ->
        expr recv;
        Option.iter expr lo;
        Option.iter expr hi
    | Ast.Expr_list es -> List.iter expr es
    | Ast.Expr_vec (_, es) -> List.iter expr es
    | Ast.Expr_record (_, fields) -> List.iter (fun (_, e) -> expr e) fields
    | Ast.Expr_block b | Ast.Expr_unsafe b | Ast.Expr_comptime b -> block b
    | Ast.Expr_if ife -> (
        expr ife.if_cond;
        block ife.if_then;
        match ife.if_else with
        | Some (Ast.Else_block b) -> block b
        | Some (Ast.Else_if e) -> expr e
        | None -> ())
    | Ast.Expr_switch (scrut, arms) ->
        expr scrut;
        List.iter
          (fun (arm : Ast.arm) ->
            Option.iter expr arm.arm_guard;
            block arm.arm_body)
          arms
    | Ast.Expr_while (_, cond, _, body) ->
        expr cond;
        block body
    | Ast.Expr_closure _ -> ()
    | Ast.Expr_intrinsic (_, args) -> List.iter expr args
    | Ast.Expr_asm (_, operands) -> List.iter (fun (e, _) -> expr e) operands
  and block (b : Ast.block) =
    List.iter
      (fun (stmt : Ast.stmt) ->
        match stmt.sdesc with
        | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> expr e
        | Ast.Stmt_decl item -> (
            match item.idesc with
            | Ast.Item_binding b -> Option.iter expr b.binit
            | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
            | Ast.Item_type_alias _ | Ast.Item_test _ | Ast.Item_comptime _
            | Ast.Item_invalid ->
                ())
        | Ast.Stmt_assign (_, _, rhs) -> expr rhs
        | Ast.Stmt_return e | Ast.Stmt_break (_, e) -> Option.iter expr e
        | Ast.Stmt_for (_, _, iter, body) ->
            expr iter;
            block body
        | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ())
      b.bstmts
  in
  expr root;
  !acc
