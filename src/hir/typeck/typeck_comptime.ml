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
exception Continue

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

let rec bind_pattern env (pat : Ast.pattern) value =
  match (pat.pat_desc, value) with
  | Ast.Pat_name id, v -> env := (id.name, v) :: !env
  | Ast.Pat_tuple pats, VArray elems when List.length pats = List.length elems
    ->
      List.iter2 (bind_pattern env) pats elems
  | Ast.Pat_record (_, fields), VRecord (_, values) ->
      List.iter
        (fun (id, sub) ->
          match List.assoc_opt id.Ast.name values with
          | Some v -> (
              match sub with
              | Some p -> bind_pattern env p v
              | None -> env := (id.name, v) :: !env)
          | None -> raise Fail)
        fields
  | Ast.Pat_wildcard, _ -> ()
  | _ -> raise Fail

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
            let n = String.length t in
            if n >= 2 && t.[0] = '"' then VStr (String.sub t 1 (n - 2))
            else if n >= 3 && t.[0] = 'r' && t.[1] = '"' then
              VStr (String.sub t 2 (n - 3))
            else if n >= 6 && String.sub t 0 3 = "```" then
              VStr (String.sub t 3 (n - 6))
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
                else if String.length lit.ltext >= 3 && lit.ltext.[0] = '\''
                then
                  let inner =
                    String.sub lit.ltext 1 (String.length lit.ltext - 2)
                  in
                  if String.length inner = 1 then
                    VInt (Int64.of_int (Char.code inner.[0]))
                  else raise Fail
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
            | None -> VInt 0L)
        | VInt _ | VFloat _ | VStr _ | VArray _ | VRecord _ -> raise Fail)
    | Ast.Expr_while (_, cond, _, body) -> (
        let rec loop () =
          step ();
          match eval_expr env cond with
          | VBool true ->
              (try ignore (eval_block env body) with Continue -> ());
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
                let arg_values =
                  List.map (fun (a : Ast.arg) -> eval_expr env a.arg_expr) args
                in
                let env' = ref [] in
                let rec bind_params params values =
                  match (params, values) with
                  | [], [] -> ()
                  | [ (p : Ast.param) ], rest when p.prest -> (
                      match p.pdesc with
                      | Ast.Param_name pid ->
                          env' := (pid.name, VArray rest) :: !env'
                      | _ -> raise Fail)
                  | (p : Ast.param) :: prest, v :: vrest ->
                      (match p.pdesc with
                      | Ast.Param_name pid -> env' := (pid.name, v) :: !env'
                      | Ast.Param_pattern pat -> bind_pattern env' pat v
                      | Ast.Param_variadic -> raise Fail);
                      bind_params prest vrest
                  | _ -> raise Fail
                in
                bind_params sig_.params arg_values;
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
        match base.edesc with
        | Ast.Expr_name path
          when List.assoc_opt
                 (match path with [ id ] -> id.name | _ -> "")
                 !env
               = None
               && List.assoc_opt
                    (match path with [ id ] -> id.name | _ -> "")
                    consts
                  = None ->
            VRecord
              ( Some
                  (String.concat "."
                     (List.map (fun (i : Ast.ident) -> i.name) path)
                  ^ "." ^ field.name),
                [] )
        | _ -> (
            match (eval_expr env base, field.Ast.name) with
            | VRecord (_, fields), name -> (
                match List.assoc_opt name fields with
                | Some v -> v
                | None -> raise Fail)
            | VStr str, "len" -> VInt (Int64.of_int (String.length str))
            | VArray elems, "len" -> VInt (Int64.of_int (List.length elems))
            | _ -> raise Fail))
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
    | Ast.Expr_switch (scrut, arms) -> eval_switch env scrut arms
    | Ast.Expr_slice (base, lo, hi, inclusive) -> (
        let lo_v =
          match lo with
          | None -> 0
          | Some e -> (
              match eval_expr env e with
              | VInt n -> Int64.to_int n
              | _ -> raise Fail)
        in
        match eval_expr env base with
        | VArray elems ->
            let len = List.length elems in
            let hi_v =
              match hi with
              | None -> len
              | Some e -> (
                  match eval_expr env e with
                  | VInt n -> Int64.to_int n + if inclusive then 1 else 0
                  | _ -> raise Fail)
            in
            if lo_v < 0 || hi_v < lo_v || hi_v > len then raise Fail
            else VArray (List.filteri (fun i _ -> i >= lo_v && i < hi_v) elems)
        | VStr str ->
            let len = String.length str in
            let hi_v =
              match hi with
              | None -> len
              | Some e -> (
                  match eval_expr env e with
                  | VInt n -> Int64.to_int n + if inclusive then 1 else 0
                  | _ -> raise Fail)
            in
            if lo_v < 0 || hi_v < lo_v || hi_v > len then raise Fail
            else VStr (String.sub str lo_v (hi_v - lo_v))
        | _ -> raise Fail)
    | Ast.Expr_tuple_index (base, idx) -> (
        match (eval_expr env base, int_of_string_opt idx) with
        | VArray elems, Some i -> (
            match List.nth_opt elems i with Some v -> v | None -> raise Fail)
        | _ -> raise Fail)
    | Ast.Expr_unwrap_optional inner -> eval_expr env inner
    | Ast.Expr_propagate inner -> eval_expr env inner
    | Ast.Expr_range (lo, hi, inclusive) ->
        let lo_v =
          match lo with
          | None -> 0L
          | Some e -> (
              match eval_expr env e with VInt n -> n | _ -> raise Fail)
        in
        let hi_v =
          match hi with
          | None -> raise Fail
          | Some e -> (
              match eval_expr env e with VInt n -> n | _ -> raise Fail)
        in
        let stop = if inclusive then Int64.add hi_v 1L else hi_v in
        let rec build acc cur =
          step ();
          if cur >= stop then List.rev acc
          else build (VInt cur :: acc) (Int64.add cur 1L)
        in
        VArray (build [] lo_v)
    | Ast.Expr_intrinsic (id, args) -> eval_intrinsic env id.name args
    | Ast.Expr_name path ->
        VRecord
          ( Some
              (String.concat "."
                 (List.map (fun (i : Ast.ident) -> i.name) path)),
            [] )
    | Ast.Expr_dot_shorthand id -> VRecord (Some id.name, [])
    | Ast.Expr_null -> VRecord (Some "null", [])
    | Ast.Expr_unsafe blk -> eval_block env blk
    | Ast.Expr_closure _ | Ast.Expr_type _ | Ast.Expr_asm _
    | Ast.Expr_unreachable | Ast.Expr_invalid ->
        raise Fail
  and eval_switch env scrut arms =
    let value = eval_expr env scrut in
    let rec go = function
      | [] -> raise Fail
      | (arm : Ast.arm) :: rest ->
          let matches =
            match arm.arm_pat with
            | None -> true
            | Some pat -> (
                match (pat.pat_desc, value) with
                | Ast.Pat_literal lit, VInt n -> (
                    match int_literal lit.ltext with
                    | Some m -> m = n
                    | None -> false)
                | Ast.Pat_literal lit, VStr str -> lit.ltext = "\"" ^ str ^ "\""
                | Ast.Pat_literal lit, VBool b -> lit.ltext = string_of_bool b
                | Ast.Pat_path path, VRecord (Some name, _) ->
                    String.concat "."
                      (List.map (fun (i : Ast.ident) -> i.name) path)
                    = name
                | Ast.Pat_range (lo, hi, inclusive), VInt n -> (
                    match (eval_expr env lo, eval_expr env hi) with
                    | VInt a, VInt b ->
                        n >= a && if inclusive then n <= b else n < b
                    | _ -> raise Fail)
                | Ast.Pat_name _, _ -> true
                | Ast.Pat_wildcard, _ -> true
                | _ -> false)
          in
          let guard_ok =
            match arm.arm_guard with
            | None -> true
            | Some g -> (
                match eval_expr env g with VBool b -> b | _ -> raise Fail)
          in
          if matches && guard_ok then eval_block env arm.arm_body else go rest
    in
    go arms
  and eval_intrinsic env name args =
    let prim_size = function
      | "u8" | "i8" | "bool" -> Some 1L
      | "u16" | "i16" -> Some 2L
      | "u32" | "i32" | "f32" | "char" -> Some 4L
      | "u64" | "i64" | "f64" | "usize" | "isize" -> Some 8L
      | "str" -> Some 16L
      | _ -> None
    in
    match (name, args) with
    | ("size_of" | "align_of"), [ { Ast.edesc = Ast.Expr_type ty; _ } ] -> (
        match ty.Ast.tdesc with
        | Ast.Ty_name [ id ] -> (
            match prim_size id.name with Some n -> VInt n | None -> raise Fail)
        | Ast.Ty_pointer _ | Ast.Ty_many_pointer _ -> VInt 8L
        | Ast.Ty_slice _ -> VInt 16L
        | _ -> raise Fail)
    | "is_error", [ arg ] -> (
        match eval_expr env arg with
        | VRecord (Some _, _) -> VBool false
        | _ -> VBool false)
    | _ -> raise Fail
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
            | Ast.Add | Ast.Add_wrap | Ast.Add_sat -> VInt (Int64.add x y)
            | Ast.Sub | Ast.Sub_wrap | Ast.Sub_sat -> VInt (Int64.sub x y)
            | Ast.Mul | Ast.Mul_wrap | Ast.Mul_sat -> VInt (Int64.mul x y)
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
                 | None -> VInt 0L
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
                 | Ast.Assign_bit_and, VInt x, VInt y -> VInt (Int64.logand x y)
                 | Ast.Assign_bit_or, VInt x, VInt y -> VInt (Int64.logor x y)
                 | Ast.Assign_bit_xor, VInt x, VInt y -> VInt (Int64.logxor x y)
                 | Ast.Assign_shl, VInt x, VInt y ->
                     VInt (Int64.shift_left x (Int64.to_int y))
                 | Ast.Assign_shr, VInt x, VInt y ->
                     VInt (Int64.shift_right x (Int64.to_int y))
                 | _ -> raise Fail
               in
               env := (id.name, next) :: List.remove_assoc id.name !env
           | Ast.Stmt_return (Some e) -> raise (Return (eval_expr env e))
           | Ast.Stmt_return None -> raise Fail
           | Ast.Stmt_break (_, Some e) ->
               raise (Break (Some (eval_expr env e)))
           | Ast.Stmt_break (_, None) -> raise (Break None)
           | Ast.Stmt_continue _ -> raise Continue
           | Ast.Stmt_for (_, pat, iter, body) -> (
               match eval_expr env iter with
               | VArray elems ->
                   List.iter
                     (fun elem ->
                       step ();
                       bind_pattern env pat elem;
                       try ignore (eval_block env body) with Continue -> ())
                     elems
               | _ -> raise Fail)
           | Ast.Stmt_assign
               ( Ast.Target_expr
                   {
                     Ast.edesc =
                       Ast.Expr_field
                         ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, field);
                     _;
                   },
                 Ast.Assign,
                 e ) -> (
               match List.assoc_opt id.name !env with
               | Some (VRecord (name, fields)) ->
                   let v = eval_expr env e in
                   let fields =
                     List.map
                       (fun (n, old) ->
                         if n = field.name then (n, v) else (n, old))
                       fields
                   in
                   env :=
                     (id.name, VRecord (name, fields))
                     :: List.remove_assoc id.name !env
               | _ -> raise Fail)
           | Ast.Stmt_decl
               {
                 Ast.idesc = Ast.Item_binding { bpattern; binit = Some init; _ };
                 _;
               } ->
               bind_pattern env bpattern (eval_expr env init)
           | Ast.Stmt_decl _ | Ast.Stmt_assign _ | Ast.Stmt_defer _
           | Ast.Stmt_errdefer _ | Ast.Stmt_invalid ->
               raise Fail)
         blk.bstmts
     with Break (Some v) -> result := Some v);
    match !result with Some v -> v | None -> VInt 0L
  in
  try Some (eval_expr (ref []) expr)
  with Fail | Return _ | Break _ | Continue -> None

let eval_int ~consts ~fns expr =
  match eval ~consts ~fns expr with
  | Some (VInt n) -> Some n
  | Some _ | None -> None
