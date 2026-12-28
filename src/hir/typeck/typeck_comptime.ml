module Ast = Va_syntax.Ast

(** Compile-time evaluator (D-MET-1): same language subset for integer and
    boolean values, with a step limit so runaway loops are compile errors. Used
    for [comptime const], array lengths, and [comptime] blocks. *)

type value =
  | VInt of int64
  | VFloat of float
  | VBool of bool
  | VStr of string
  | VArray of value list
  | VRecord of string option * (string * value) list

type fn_decl = string * Ast.fn_sig * Ast.block

exception Fail
exception Return of value
exception Break of value option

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

let eval ~consts ~fns expr =
  let steps = ref 0 in
  let step () =
    incr steps;
    if !steps > 1_000_000 then raise Fail
  in
  let rec eval_expr (env : (string * value) list ref) (e : Ast.expr) : value =
    step ();
    match e.edesc with
    | Ast.Expr_literal lit -> (
        match lit.lkind with
        | Ast.Lit_string | Ast.Lit_raw_string | Ast.Lit_fenced_string ->
            let t = lit.ltext in
            if String.length t >= 2 && t.[0] = '"' then
              VStr (String.sub t 1 (String.length t - 2))
            else raise Fail
        | Ast.Lit_float -> (
            match
              float_of_string_opt
                (String.concat "" (String.split_on_char '_' lit.ltext))
            with
            | Some f -> VFloat f
            | None -> raise Fail)
        | Ast.Lit_int | Ast.Lit_char | Ast.Lit_bool -> (
            match int_literal lit.ltext with
            | Some n -> VInt n
            | None ->
                if lit.ltext = "true" then VBool true
                else if lit.ltext = "false" then VBool false
                else raise Fail))
    | Ast.Expr_name [ id ] -> (
        match List.assoc_opt id.name !env with
        | Some v -> v
        | None -> (
            match List.assoc_opt id.name consts with
            | Some v -> v
            | None -> raise Fail))
    | Ast.Expr_unary (op, a) -> (
        match (op, eval_expr env a) with
        | Ast.Neg, VInt n -> VInt (Int64.neg n)
        | Ast.Neg, VFloat f -> VFloat (-.f)
        | Ast.Not, VBool b -> VBool (not b)
        | Ast.Bit_not, VInt n -> VInt (Int64.lognot n)
        | _ -> raise Fail)
    | Ast.Expr_binary (op, a, b) -> eval_binary env op a b
    | Ast.Expr_if { if_cond; if_then; if_else; _ } -> (
        match eval_expr env if_cond with
        | VBool true -> eval_block env if_then
        | VBool false -> (
            match if_else with
            | Some (Ast.Else_block blk) -> eval_block env blk
            | Some (Ast.Else_if e2) -> eval_expr env e2
            | None -> raise Fail)
        | VInt _ | VFloat _ | VStr _ | VArray _ | VRecord _ -> raise Fail)
    | Ast.Expr_while (_, cond, _, body) -> (
        let rec loop () =
          step ();
          match eval_expr env cond with
          | VBool true ->
              (try ignore (eval_block env body) with Break _ -> raise Fail);
              loop ()
          | VBool false -> VInt 0L
          | VInt _ | VFloat _ | VStr _ | VArray _ | VRecord _ -> raise Fail
        in
        try loop () with Break (Some v) -> v | Break None -> VInt 0L)
    | Ast.Expr_block blk | Ast.Expr_comptime blk -> eval_block env blk
    | Ast.Expr_call (callee, args) -> (
        match callee.edesc with
        | Ast.Expr_name [ id ] -> (
            match List.find_opt (fun (n, _, _) -> n = id.name) fns with
            | Some (_, (sig_ : Ast.fn_sig), body) -> (
                let params =
                  List.filter_map
                    (fun (p : Ast.param) ->
                      match p.pdesc with
                      | Ast.Param_name pid -> Some pid.name
                      | Ast.Param_pattern _ | Ast.Param_variadic -> None)
                    sig_.params
                in
                if List.length params <> List.length args then raise Fail;
                let arg_values =
                  List.map (fun (a : Ast.arg) -> eval_expr env a.arg_expr) args
                in
                let env' = ref (List.combine params arg_values) in
                try eval_block env' body with Return v -> v)
            | None -> raise Fail)
        | _ -> raise Fail)
    | Ast.Expr_list elems -> VArray (List.map (eval_expr env) elems)
    | Ast.Expr_record (name, fields) ->
        VRecord
          ( Option.map
              (fun path ->
                String.concat "."
                  (List.map (fun (id : Ast.ident) -> id.name) path))
              name,
            List.map (fun (id, e) -> (id.Ast.name, eval_expr env e)) fields )
    | Ast.Expr_field (base, field) -> (
        match (eval_expr env base, field.Ast.name) with
        | VRecord (_, fields), name -> (
            match List.assoc_opt name fields with
            | Some v -> v
            | None -> raise Fail)
        | VStr str, "len" -> VInt (Int64.of_int (String.length str))
        | VArray elems, "len" -> VInt (Int64.of_int (List.length elems))
        | _ -> raise Fail)
    | Ast.Expr_index (base, index) -> (
        match (eval_expr env base, eval_expr env index) with
        | VArray elems, VInt i -> (
            match List.nth_opt elems (Int64.to_int i) with
            | Some v -> v
            | None -> raise Fail)
        | VStr str, VInt i ->
            let i = Int64.to_int i in
            if i < 0 || i >= String.length str then raise Fail
            else VInt (Int64.of_int (Char.code str.[i]))
        | _ -> raise Fail)
    | Ast.Expr_switch _ | Ast.Expr_unsafe _ | Ast.Expr_closure _
    | Ast.Expr_intrinsic _ | Ast.Expr_type _ | Ast.Expr_null | Ast.Expr_name _
    | Ast.Expr_dot_shorthand _ | Ast.Expr_range _ | Ast.Expr_propagate _
    | Ast.Expr_unwrap_optional _ | Ast.Expr_slice _ | Ast.Expr_tuple_index _
    | Ast.Expr_asm _ | Ast.Expr_unreachable | Ast.Expr_invalid ->
        raise Fail
  and eval_binary env op a b =
    match op with
    | Ast.And -> (
        match eval_expr env a with
        | VBool false -> VBool false
        | VBool true -> eval_expr env b
        | VInt _ | VFloat _ | VStr _ | VArray _ | VRecord _ -> raise Fail)
    | Ast.Or -> (
        match eval_expr env a with
        | VBool true -> VBool true
        | VBool false -> eval_expr env b
        | VInt _ | VFloat _ | VStr _ | VArray _ | VRecord _ -> raise Fail)
    | _ -> (
        match (eval_expr env a, eval_expr env b) with
        | VInt x, VInt y -> (
            match op with
            | Ast.Add -> VInt (Int64.add x y)
            | Ast.Sub -> VInt (Int64.sub x y)
            | Ast.Mul -> VInt (Int64.mul x y)
            | Ast.Div -> if y = 0L then raise Fail else VInt (Int64.div x y)
            | Ast.Rem -> if y = 0L then raise Fail else VInt (Int64.rem x y)
            | Ast.Bit_and -> VInt (Int64.logand x y)
            | Ast.Bit_or -> VInt (Int64.logor x y)
            | Ast.Bit_xor -> VInt (Int64.logxor x y)
            | Ast.Shl -> VInt (Int64.shift_left x (Int64.to_int y))
            | Ast.Shr -> VInt (Int64.shift_right x (Int64.to_int y))
            | Ast.Eq -> VBool (x = y)
            | Ast.Not_eq -> VBool (x <> y)
            | Ast.Lt -> VBool (x < y)
            | Ast.Le -> VBool (x <= y)
            | Ast.Gt -> VBool (x > y)
            | Ast.Ge -> VBool (x >= y)
            | _ -> raise Fail)
        | VFloat x, VFloat y -> (
            match op with
            | Ast.Add -> VFloat (x +. y)
            | Ast.Sub -> VFloat (x -. y)
            | Ast.Mul -> VFloat (x *. y)
            | Ast.Div -> VFloat (x /. y)
            | Ast.Rem -> VFloat (mod_float x y)
            | Ast.Eq -> VBool (x = y)
            | Ast.Not_eq -> VBool (x <> y)
            | Ast.Lt -> VBool (x < y)
            | Ast.Le -> VBool (x <= y)
            | Ast.Gt -> VBool (x > y)
            | Ast.Ge -> VBool (x >= y)
            | _ -> raise Fail)
        | VBool x, VBool y -> (
            match op with
            | Ast.Eq -> VBool (x = y)
            | Ast.Not_eq -> VBool (x <> y)
            | _ -> raise Fail)
        | VStr x, VStr y -> (
            match op with
            | Ast.Eq -> VBool (x = y)
            | Ast.Not_eq -> VBool (x <> y)
            | Ast.Add -> VStr (x ^ y)
            | _ -> raise Fail)
        | _ -> raise Fail)
  and eval_block (env : (string * value) list ref) (blk : Ast.block) : value =
    let result = ref None in
    (try
       List.iter
         (fun (stmt : Ast.stmt) ->
           step ();
           match stmt.sdesc with
           | Ast.Stmt_expr e -> result := Some (eval_expr env e)
           | Ast.Stmt_decl
               {
                 Ast.idesc =
                   Ast.Item_binding
                     {
                       bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
                       binit = Some init;
                       _;
                     };
                 _;
               } ->
               env := (id.name, eval_expr env init) :: !env
           | Ast.Stmt_assign
               (Ast.Target_expr { Ast.edesc = Ast.Expr_name [ id ]; _ }, op, e)
             ->
               let cur =
                 match List.assoc_opt id.name !env with
                 | Some v -> v
                 | None -> raise Fail
               in
               let rhs = eval_expr env e in
               let next =
                 match (op, cur, rhs) with
                 | Ast.Assign, _, v -> v
                 | Ast.Assign_add, VInt x, VInt y -> VInt (Int64.add x y)
                 | Ast.Assign_sub, VInt x, VInt y -> VInt (Int64.sub x y)
                 | Ast.Assign_mul, VInt x, VInt y -> VInt (Int64.mul x y)
                 | Ast.Assign_div, VInt x, VInt y ->
                     if y = 0L then raise Fail else VInt (Int64.div x y)
                 | Ast.Assign_rem, VInt x, VInt y ->
                     if y = 0L then raise Fail else VInt (Int64.rem x y)
                 | _ -> raise Fail
               in
               env := (id.name, next) :: List.remove_assoc id.name !env
           | Ast.Stmt_return (Some e) -> raise (Return (eval_expr env e))
           | Ast.Stmt_return None -> raise Fail
           | Ast.Stmt_break (_, Some e) ->
               raise (Break (Some (eval_expr env e)))
           | Ast.Stmt_break (_, None) -> raise (Break None)
           | Ast.Stmt_decl _ | Ast.Stmt_assign _ | Ast.Stmt_continue _
           | Ast.Stmt_defer _ | Ast.Stmt_errdefer _ | Ast.Stmt_for _
           | Ast.Stmt_invalid ->
               raise Fail)
         blk.bstmts
     with Break (Some v) -> result := Some v);
    match !result with Some v -> v | None -> VInt 0L
  in
  try Some (eval_expr (ref []) expr) with Fail | Return _ | Break _ -> None

let eval_int ~consts ~fns expr =
  match eval ~consts ~fns expr with
  | Some (VInt n) -> Some n
  | Some _ | None -> None
