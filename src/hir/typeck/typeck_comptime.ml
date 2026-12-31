module Ast = Va_syntax.Ast

(** Compile-time evaluator (D-MET-1): same language subset for integer and
    boolean values, with a step limit so runaway loops are compile errors. Used
    for [comptime const], array lengths, and [comptime] blocks. *)

type value = Typeck_comptime_env.value =
  | VInt of int64
  | VFloat of float
  | VBool of bool
  | VStr of string
  | VArray of value list
  | VVec of string option * value list
  | VRecord of string option * (string * value) list

type fn_decl = string * Ast.fn_sig * Ast.block

open Typeck_comptime_arith
open Typeck_comptime_env
module CV = Typeck_comptime_vec

let rec ast_ty_equal (a : Ast.ty) (b : Ast.ty) =
  let names path = List.map (fun (i : Ast.ident) -> i.name) path in
  match (a.tdesc, b.tdesc) with
  | Ast.Ty_name x, Ast.Ty_name y -> names x = names y
  | Ast.Ty_applied (x, xs), Ast.Ty_applied (y, ys) ->
      names x = names y
      && List.length xs = List.length ys
      && List.for_all2 ast_ty_equal xs ys
  | Ast.Ty_optional x, Ast.Ty_optional y -> ast_ty_equal x y
  | Ast.Ty_pointer x, Ast.Ty_pointer y -> ast_ty_equal x y
  | Ast.Ty_many_pointer x, Ast.Ty_many_pointer y -> ast_ty_equal x y
  | Ast.Ty_sentinel_pointer (sx, x), Ast.Ty_sentinel_pointer (sy, y) -> (
      ast_ty_equal x y
      &&
      match (sx, sy) with
      | None, None -> true
      | Some ex, Some ey -> (
          match (ex.edesc, ey.edesc) with
          | Ast.Expr_literal lx, Ast.Expr_literal ly -> lx.ltext = ly.ltext
          | _ -> false)
      | _ -> false)
  | Ast.Ty_slice (cx, x), Ast.Ty_slice (cy, y) -> cx = cy && ast_ty_equal x y
  | Ast.Ty_array (lx, x), Ast.Ty_array (ly, y) -> (
      ast_ty_equal x y
      &&
      match (lx.edesc, ly.edesc) with
      | Ast.Expr_literal a, Ast.Expr_literal b -> (
          match (int_literal a.ltext, int_literal b.ltext) with
          | Some m, Some n -> m = n
          | _ -> a.ltext = b.ltext)
      | _ -> false)
  | Ast.Ty_tuple xs, Ast.Ty_tuple ys ->
      List.length xs = List.length ys && List.for_all2 ast_ty_equal xs ys
  | Ast.Ty_record xs, Ast.Ty_record ys ->
      let sorted fields =
        List.sort
          (fun (f : Ast.field) (g : Ast.field) ->
            String.compare f.fname.name g.fname.name)
          fields
      in
      let xs = sorted xs and ys = sorted ys in
      List.length xs = List.length ys
      && List.for_all2
           (fun (f : Ast.field) (g : Ast.field) ->
             f.fname.name = g.fname.name && ast_ty_equal f.fty g.fty)
           xs ys
  | Ast.Ty_fn x, Ast.Ty_fn y -> (
      List.length x.params = List.length y.params
      && List.for_all2
           (fun (px : Ast.param) (py : Ast.param) ->
             match (px.pty, py.pty) with
             | Some tx, Some ty -> ast_ty_equal tx ty
             | None, None -> true
             | _ -> false)
           x.params y.params
      &&
      match (x.ret, y.ret) with
      | Some tx, Some ty -> ast_ty_equal tx ty
      | None, None -> true
      | _ -> false)
  | Ast.Ty_union xs, Ast.Ty_union ys ->
      List.length xs = List.length ys
      && List.for_all (fun x -> List.exists (ast_ty_equal x) ys) xs
  | Ast.Ty_literal x, Ast.Ty_literal y -> x.ltext = y.ltext
  | Ast.Ty_error, Ast.Ty_error -> true
  | Ast.Ty_null, Ast.Ty_null -> true
  | _ -> false

let eval_result ~consts ?(const_widths = []) ~fns ?layout ?offset ?type_pred
    ?type_eq ?vec_shape expr =
  let steps = ref 0 in
  let step () =
    incr steps;
    if !steps > 1_000_000 then
      fail_msg
        "compile-time evaluation ran too long (over a million steps); simplify \
         the initializer or compute it at runtime with a plain `const`"
  in
  let const_value name =
    match List.assoc_opt name consts with
    | Some v -> Some (tag_width (List.assoc_opt name const_widths) (of_value v))
    | None -> None
  in
  (* Vector shape of a written type: the caller's resolver knows
     aliases ([@splat(Wide, x)]), the written [vec(T, N)] form is
     read directly. *)
  let vec_shape_of_ty (ty : Ast.ty) =
    match vec_shape with
    | Some resolve -> (
        match resolve ty with
        | Some _ as shape -> shape
        | None -> (
            match ty.Ast.tdesc with
            | Ast.Ty_applied
                ( [ vec_id ],
                  [
                    { Ast.tdesc = Ast.Ty_name [ lane ]; _ };
                    { Ast.tdesc = Ast.Ty_literal lit; _ };
                  ] )
              when vec_id.name = "vec" -> (
                match int_of_string_opt lit.Ast.ltext with
                | Some n ->
                    Some
                      ( (if is_lane_name lane.name then Some lane.name else None),
                        n )
                | None -> None)
            | _ -> None))
    | None -> (
        match ty.Ast.tdesc with
        | Ast.Ty_applied
            ( [ vec_id ],
              [
                { Ast.tdesc = Ast.Ty_name [ lane ]; _ };
                { Ast.tdesc = Ast.Ty_literal lit; _ };
              ] )
          when vec_id.name = "vec" -> (
            match int_of_string_opt lit.Ast.ltext with
            | Some n ->
                Some
                  ((if is_lane_name lane.name then Some lane.name else None), n)
            | None -> None)
        | _ -> None)
  in

  (* Type comparison at compile time: [T == i32], [@type_eq(A, B)], and
     [switch T]. The caller's resolver knows semantic identity
     (aliases, re-exports, nominal declarations); without one, written
     types compare structurally, which is exact once generic expansion
     has substituted concrete types. *)
  let types_equal (a : Ast.ty) (b : Ast.ty) =
    match type_eq with
    | Some resolve -> (
        match resolve a b with
        | Some verdict -> verdict
        | None -> ast_ty_equal a b)
    | None -> ast_ty_equal a b
  in
  let type_of_expr env (e : Ast.expr) : Ast.ty option =
    let type_shaped name =
      List.mem name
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
      || (String.length name > 0 && name.[0] >= 'A' && name.[0] <= 'Z')
    in
    let rec go (e : Ast.expr) =
      match e.edesc with
      | Ast.Expr_type ty -> Some ty
      | Ast.Expr_name path -> (
          match (path, List.rev path) with
          | [ id ], _ when env_lookup env id.name <> None -> None
          | [ id ], _ when const_value id.name <> None -> None
          | _, last :: _ when type_shaped last.name ->
              Some { Ast.tdesc = Ast.Ty_name path; tspan = e.espan }
          | _ -> None)
      | Ast.Expr_field _ -> (
          let rec flatten (x : Ast.expr) =
            match x.edesc with
            | Ast.Expr_name path -> Some path
            | Ast.Expr_field (recv, field) ->
                Option.map (fun p -> p @ [ field ]) (flatten recv)
            | _ -> None
          in
          match flatten e with
          | Some path -> (
              match List.rev path with
              | last :: _ when type_shaped last.name ->
                  Some { Ast.tdesc = Ast.Ty_name path; tspan = e.espan }
              | _ -> None)
          | None -> None)
      | Ast.Expr_unary (Ast.Deref, inner) ->
          Option.map
            (fun ty -> { Ast.tdesc = Ast.Ty_pointer ty; tspan = e.espan })
            (go inner)
      | _ -> None
    in
    go e
  in
  let rec eval_expr (env : env) (e : Ast.expr) : ivalue =
    step ();
    match e.edesc with
    | Ast.Expr_literal lit -> (
        match lit.lkind with
        | Ast.Lit_string | Ast.Lit_raw_string | Ast.Lit_fenced_string ->
            let t = lit.ltext in
            let n = String.length t in
            if n >= 2 && t.[0] = '"' then
              IStr (decode_escapes (String.sub t 1 (n - 2)))
            else if n >= 3 && t.[0] = 'r' && t.[1] = '"' then
              IStr (String.sub t 2 (n - 3))
            else if n >= 6 && String.sub t 0 3 = "```" then
              let inner = String.sub t 3 (n - 6) in
              IStr
                (if String.length inner > 0 && inner.[0] = '\n' then
                   String.sub inner 1 (String.length inner - 1)
                 else inner)
            else raise Fail
        | Ast.Lit_float -> (
            match
              float_of_string_opt
                (String.concat "" (String.split_on_char '_' lit.ltext))
            with
            | Some f -> IFloat f
            | None -> raise Fail)
        | Ast.Lit_int -> (
            match int_literal lit.ltext with
            | Some n -> IInt (n, None)
            | None ->
                (* A literal is a compile-time constant; failing here
                   means it overflows the i64 range compile-time
                   integer values are represented in, not that it is a
                   runtime value. Name that cause so callers do not
                   report a misleading not-a-constant error. *)
                fail_msg
                  ("integer literal " ^ lit.ltext
                 ^ " does not fit in i64, the range of compile-time integer \
                    values"))
        | Ast.Lit_char | Ast.Lit_bool -> (
            match int_literal lit.ltext with
            | Some n -> IInt (n, None)
            | None -> (
                if lit.ltext = "true" then IBool true
                else if lit.ltext = "false" then IBool false
                else
                  match char_literal_value lit.ltext with
                  | Some n -> IInt (n, Some "char")
                  | None -> raise Fail)))
    | Ast.Expr_name [ id ] when id.name = "void" -> IRecord (Some "void", [])
    | Ast.Expr_name [ id ] -> (
        match env_lookup env id.name with
        | Some v -> v
        | None -> (
            match const_value id.name with Some v -> v | None -> raise Fail))
    | Ast.Expr_unary (Ast.Neg, { Ast.edesc = Ast.Expr_literal lit; _ })
      when lit.lkind = Ast.Lit_int
           &&
           let t =
             String.lowercase_ascii
               (String.concat "" (String.split_on_char '_' lit.ltext))
           in
           t = "9223372036854775808" || t = "0x8000000000000000" ->
        (* The one magnitude that only fits once negated. *)
        IInt (Int64.min_int, None)
    | Ast.Expr_unary (op, a) -> (
        match (op, eval_expr env a) with
        | Ast.Neg, IInt (n, width) ->
            if n = Int64.min_int then
              fail_msg "integer overflow in compile-time negation"
            else
              let r = Int64.neg n in
              IInt
                ( (match width with Some w -> check_in_width w r | None -> r),
                  width )
        | Ast.Neg, IFloat f -> IFloat (-.f)
        | Ast.Not, IBool b -> IBool (not b)
        | Ast.Bit_not, IInt (n, width) ->
            IInt
              ( (match width with
                | Some w -> wrap_in_width w (Int64.lognot n)
                | None -> Int64.lognot n),
                width )
        | (Ast.Neg | Ast.Not | Ast.Bit_not), IVec (lane, elems) ->
            CV.vec_unary op lane elems
        | _ -> raise Fail)
    | Ast.Expr_binary (op, a, b) -> eval_binary env op a b
    | Ast.Expr_if { if_cond; if_then; if_else; _ } -> (
        match eval_expr env if_cond with
        | IBool true -> eval_block env if_then
        | IBool false -> (
            match if_else with
            | Some (Ast.Else_block blk) -> eval_block env blk
            | Some (Ast.Else_if e2) -> eval_expr env e2
            | None -> IInt (0L, None))
        | IInt _ | IFloat _ | IStr _ | IArray _ | IVec _ | IRecord _ ->
            raise Fail)
    | Ast.Expr_while (_, cond, _, body) -> (
        let rec loop () =
          step ();
          match eval_expr env cond with
          | IBool true ->
              (try ignore (eval_block env body) with Continue -> ());
              loop ()
          | IBool false -> IInt (0L, None)
          | IInt _ | IFloat _ | IStr _ | IArray _ | IVec _ | IRecord _ ->
              raise Fail
        in
        try loop () with Break (Some v) -> v | Break None -> IInt (0L, None))
    | Ast.Expr_block blk | Ast.Expr_comptime blk -> eval_block env blk
    | Ast.Expr_call (callee, args) -> (
        match callee.edesc with
        | Ast.Expr_name [ id ] when int_range_of_name id.name <> None -> (
            match args with
            | [ arg ] -> (
                match eval_expr env arg.arg_expr with
                | IInt (n, _) -> (
                    match int_range_of_name id.name with
                    | Some (lo, hi) ->
                        if n < lo || n > hi then
                          fail_msg
                            ("value " ^ Int64.to_string n ^ " does not fit in "
                           ^ id.name ^ " at compile time")
                        else IInt (n, Some id.name)
                    | None -> raise Fail)
                | IFloat f ->
                    IInt
                      (check_in_width id.name (Int64.of_float f), Some id.name)
                | IBool b -> IInt ((if b then 1L else 0L), Some id.name)
                | IStr _ | IArray _ | IVec _ | IRecord _ -> raise Fail)
            | _ -> raise Fail)
        | Ast.Expr_name [ id ]
          when id.name = "f32" || id.name = "f64" || id.name = "bool" -> (
            match args with
            | [ arg ] -> (
                match (id.name, eval_expr env arg.arg_expr) with
                | ("f32" | "f64"), IInt (n, _) -> IFloat (Int64.to_float n)
                | ("f32" | "f64"), IFloat f -> IFloat f
                | "bool", IBool b -> IBool b
                | _ -> raise Fail)
            | _ -> raise Fail)
        | Ast.Expr_name [ id ] -> (
            match List.find_opt (fun (n, _, _) -> n = id.name) fns with
            | Some (_, (sig_ : Ast.fn_sig), body) ->
                let evaluated =
                  List.map
                    (fun (a : Ast.arg) -> (a, eval_expr env a.arg_expr))
                    args
                in
                let env' = make_env () in
                bind_call_args env' sig_ evaluated;
                let result =
                  try
                    ignore (eval_block env' body);
                    (* No implicit return: falling off the end is void.
                       A value-returning function that does this already
                       drew a missing-return diagnostic when checked. *)
                    IRecord (Some "void", [])
                  with Return v -> v
                in
                tag_width (width_of_ast_ty sig_.ret) result
            | None -> raise Fail)
        | _ -> raise Fail)
    | Ast.Expr_list elems -> IArray (List.map (eval_expr env) elems)
    | Ast.Expr_vec (ty, elems) ->
        let lane =
          match vec_shape_of_ty ty with Some (lane, _) -> lane | None -> None
        in
        IVec (lane, List.map (fun e -> tag_lane lane (eval_expr env e)) elems)
    | Ast.Expr_record (name, fields) ->
        IRecord
          ( Option.map
              (fun path ->
                String.concat "."
                  (List.map (fun (id : Ast.ident) -> id.name) path))
              name,
            List.map (fun (id, e) -> (id.Ast.name, eval_expr env e)) fields )
    | Ast.Expr_field (base, field) -> (
        let rec flatten (e : Ast.expr) =
          match e.Ast.edesc with
          | Ast.Expr_name path ->
              Some (List.map (fun (i : Ast.ident) -> i.name) path)
          | Ast.Expr_field (b, f) -> (
              match flatten b with
              | Some path -> Some (path @ [ f.name ])
              | None -> None)
          | _ -> None
        in
        match flatten base with
        | Some path
          when List.assoc_opt (String.concat "." (path @ [ field.name ])) consts
               <> None ->
            Option.get (const_value (String.concat "." (path @ [ field.name ])))
        | _ -> (
            match base.edesc with
            | Ast.Expr_name path
              when env_lookup env
                     (match path with [ id ] -> id.name | _ -> "")
                   = None
                   && List.assoc_opt
                        (match path with [ id ] -> id.name | _ -> "")
                        consts
                      = None ->
                IRecord
                  ( Some
                      (String.concat "."
                         (List.map (fun (i : Ast.ident) -> i.name) path)
                      ^ "." ^ field.name),
                    [] )
            | _ -> (
                match (eval_expr env base, field.Ast.name) with
                | IRecord (_, fields), name -> (
                    match List.assoc_opt name fields with
                    | Some v -> v
                    | None -> raise Fail)
                | IStr str, "len" ->
                    IInt (Int64.of_int (String.length str), Some "usize")
                | IArray elems, "len" ->
                    IInt (Int64.of_int (List.length elems), Some "usize")
                | _ -> raise Fail)))
    | Ast.Expr_index (base, index) -> (
        match (eval_expr env base, eval_expr env index) with
        | IArray elems, IInt (i, _) -> (
            match List.nth_opt elems (Int64.to_int i) with
            | Some v -> v
            | None ->
                fail_msg
                  ("index " ^ Int64.to_string i
                 ^ " is out of bounds at compile time"))
        | IVec (_, elems), IInt (i, _) -> (
            match List.nth_opt elems (Int64.to_int i) with
            | Some v -> v
            | None ->
                fail_msg
                  ("index " ^ Int64.to_string i
                 ^ " is out of bounds at compile time"))
        | IStr str, IInt (i, _) ->
            let i = Int64.to_int i in
            if i < 0 || i >= String.length str then raise Fail
            else IInt (Int64.of_int (Char.code str.[i]), Some "u8")
        | _ -> raise Fail)
    | Ast.Expr_switch (scrut, arms) -> eval_switch env scrut arms
    | Ast.Expr_slice (base, lo, hi, inclusive) -> (
        let lo_v =
          match lo with
          | None -> 0
          | Some e -> (
              match eval_expr env e with
              | IInt (n, _) -> Int64.to_int n
              | _ -> raise Fail)
        in
        match eval_expr env base with
        | IArray elems ->
            let len = List.length elems in
            let hi_v =
              match hi with
              | None -> len
              | Some e -> (
                  match eval_expr env e with
                  | IInt (n, _) -> Int64.to_int n + if inclusive then 1 else 0
                  | _ -> raise Fail)
            in
            if lo_v < 0 || hi_v < lo_v || hi_v > len then raise Fail
            else IArray (List.filteri (fun i _ -> i >= lo_v && i < hi_v) elems)
        | IStr str ->
            let len = String.length str in
            let hi_v =
              match hi with
              | None -> len
              | Some e -> (
                  match eval_expr env e with
                  | IInt (n, _) -> Int64.to_int n + if inclusive then 1 else 0
                  | _ -> raise Fail)
            in
            if lo_v < 0 || hi_v < lo_v || hi_v > len then raise Fail
            else IStr (String.sub str lo_v (hi_v - lo_v))
        | _ -> raise Fail)
    | Ast.Expr_tuple_index (base, idx) -> (
        match (eval_expr env base, int_of_string_opt idx) with
        | IArray elems, Some i -> (
            match List.nth_opt elems i with Some v -> v | None -> raise Fail)
        | _ -> raise Fail)
    | Ast.Expr_unwrap_optional inner -> eval_expr env inner
    | Ast.Expr_propagate inner -> eval_expr env inner
    | Ast.Expr_range (lo, hi, inclusive) ->
        let lo_v =
          match lo with
          | None -> 0L
          | Some e -> (
              match eval_expr env e with IInt (n, _) -> n | _ -> raise Fail)
        in
        let hi_v =
          match hi with
          | None -> raise Fail
          | Some e -> (
              match eval_expr env e with IInt (n, _) -> n | _ -> raise Fail)
        in
        let stop = if inclusive then checked_add hi_v 1L else hi_v in
        let rec build acc cur =
          step ();
          if cur >= stop then List.rev acc
          else build (IInt (cur, None) :: acc) (Int64.add cur 1L)
        in
        IArray (build [] lo_v)
    | Ast.Expr_intrinsic (id, args) -> eval_intrinsic env id.name args
    | Ast.Expr_name path -> (
        let dotted =
          String.concat "." (List.map (fun (i : Ast.ident) -> i.name) path)
        in
        match const_value dotted with
        | Some v -> v
        | None -> IRecord (Some dotted, []))
    | Ast.Expr_dot_shorthand id -> IRecord (Some id.name, [])
    | Ast.Expr_null -> IRecord (Some "null", [])
    | Ast.Expr_unsafe blk -> eval_block env blk
    | Ast.Expr_closure _ | Ast.Expr_type _ | Ast.Expr_asm _
    | Ast.Expr_unreachable | Ast.Expr_invalid ->
        raise Fail
  and eval_switch env scrut arms =
    match type_of_expr env scrut with
    | Some scrut_ty ->
        let rec go = function
          | [] -> raise Fail
          | (arm : Ast.arm) :: rest ->
              let matches =
                match arm.arm_pat with
                | None -> true
                | Some { Ast.pat_desc = Ast.Pat_type ty; _ } ->
                    types_equal scrut_ty ty
                | Some { Ast.pat_desc = Ast.Pat_wildcard; _ } -> true
                | Some _ -> false
              in
              if not matches then go rest
              else
                let guard_ok =
                  match arm.arm_guard with
                  | None -> true
                  | Some g -> (
                      match eval_expr env g with
                      | IBool b -> b
                      | _ -> raise Fail)
                in
                if guard_ok then eval_block env arm.arm_body else go rest
        in
        go arms
    | None -> eval_switch_value env scrut arms
  and eval_switch_value env scrut arms =
    let value = eval_expr env scrut in
    let rec go = function
      | [] -> raise Fail
      | (arm : Ast.arm) :: rest ->
          let matches =
            match arm.arm_pat with
            | None -> true
            | Some pat -> (
                match (pat.pat_desc, value) with
                | Ast.Pat_literal lit, IInt (n, _) -> (
                    match int_literal lit.ltext with
                    | Some m -> m = n
                    | None -> false)
                | Ast.Pat_literal lit, IStr str ->
                    String.length lit.ltext >= 2
                    && decode_escapes
                         (String.sub lit.ltext 1 (String.length lit.ltext - 2))
                       = str
                | Ast.Pat_literal lit, IBool b -> lit.ltext = string_of_bool b
                | Ast.Pat_path path, IRecord (Some name, _) ->
                    String.concat "."
                      (List.map (fun (i : Ast.ident) -> i.name) path)
                    = name
                | Ast.Pat_range (lo, hi, inclusive), IInt (n, _) -> (
                    match (eval_expr env lo, eval_expr env hi) with
                    | IInt (a, _), IInt (b, _) ->
                        n >= a && if inclusive then n <= b else n < b
                    | _ -> raise Fail)
                | Ast.Pat_name _, _ -> true
                | Ast.Pat_wildcard, _ -> true
                | _ -> false)
          in
          if not matches then go rest
          else
            (* Pattern and payload names are bound for the guard and body,
               and go out of scope with the arm. *)
            let outer_depth = env_depth env in
            env_set_depth env (outer_depth + 1);
            (match arm.arm_pat with
            | Some { Ast.pat_desc = Ast.Pat_name id; _ } ->
                env_bind env id.name value
            | Some pat -> ( try bind_pattern env pat value with Fail -> ())
            | None -> ());
            (match (arm.arm_payload, value) with
            | _ :: _, IRecord (_, fields) ->
                List.iter2
                  (fun (id : Ast.ident) (_, v) -> env_bind env id.name v)
                  arm.arm_payload
                  (List.filteri
                     (fun i _ -> i < List.length arm.arm_payload)
                     fields)
            | _ -> ());
            let guard_ok =
              match arm.arm_guard with
              | None -> true
              | Some g -> (
                  match eval_expr env g with IBool b -> b | _ -> raise Fail)
            in
            if guard_ok then (
              let result =
                try eval_block env arm.arm_body
                with e ->
                  env_restore env outer_depth;
                  raise e
              in
              env_restore env outer_depth;
              result)
            else (
              env_restore env outer_depth;
              go rest)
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
        match layout with
        | Some layout_of -> (
            match layout_of ty with
            | Some (size, align) ->
                IInt
                  ( Int64.of_int (if name = "size_of" then size else align),
                    Some "usize" )
            | None -> raise Fail)
        | None -> (
            match ty.Ast.tdesc with
            | Ast.Ty_name [ id ] -> (
                match prim_size id.name with
                | Some n -> IInt (n, Some "usize")
                | None -> raise Fail)
            | Ast.Ty_pointer _ | Ast.Ty_many_pointer _ -> IInt (8L, Some "usize")
            | Ast.Ty_slice _ -> IInt (16L, Some "usize")
            | _ -> raise Fail))
    | ( "offset_of",
        [
          { Ast.edesc = Ast.Expr_type ty; _ };
          { Ast.edesc = Ast.Expr_name [ field ]; _ };
        ] ) -> (
        match offset with
        | Some offset_of -> (
            match offset_of ty field.name with
            | Some n -> IInt (Int64.of_int n, Some "usize")
            | None -> raise Fail)
        | None -> raise Fail)
    | "name_of", [ arg ] -> (
        (* The operand is a declaration reference, resolved by the
           checker; evaluation is just its last identifier as written.
           A call form is only the generic type form, which generic
           expansion normally folds before evaluation. *)
        let rec decl_name (e : Ast.expr) =
          match e.Ast.edesc with
          | Ast.Expr_name path -> (
              match List.rev path with
              | id :: _ -> Some id.Ast.name
              | [] -> None)
          | Ast.Expr_field (_, id) -> Some id.Ast.name
          | Ast.Expr_type ty -> (
              match ty.Ast.tdesc with
              | Ast.Ty_name path | Ast.Ty_applied (path, _) -> (
                  match List.rev path with
                  | id :: _ -> Some id.Ast.name
                  | [] -> None)
              | _ -> None)
          | Ast.Expr_call (callee, (_ :: _ as call_args))
            when List.for_all
                   (fun (a : Ast.arg) ->
                     match a.Ast.arg_expr.Ast.edesc with
                     | Ast.Expr_type _ | Ast.Expr_name _ | Ast.Expr_field _
                     | Ast.Expr_call _ ->
                         true
                     | _ -> false)
                   call_args ->
              decl_name callee
          | _ -> None
        in
        match decl_name arg with Some name -> IStr name | None -> raise Fail)
    | "type_eq", [ a; b ] -> (
        (* [@type_eq(value, T)] reflection: a literal value carries
           its default type here. Named values are decided by the
           checker, which knows their declared type; this evaluator
           only sees compile-time values. *)
        let literal_ty (e : Ast.expr) : Ast.ty option =
          let named name =
            Some
              {
                Ast.tdesc = Ast.Ty_name [ { Ast.name; nspan = e.espan } ];
                tspan = e.espan;
              }
          in
          match e.edesc with
          | Ast.Expr_literal lit -> (
              match lit.lkind with
              | Ast.Lit_int -> named "i32"
              | Ast.Lit_float -> named "f64"
              | Ast.Lit_string | Ast.Lit_raw_string | Ast.Lit_fenced_string ->
                  named "str"
              | Ast.Lit_char -> named "char"
              | Ast.Lit_bool -> named "bool")
          | _ -> None
        in
        let a_ty =
          match type_of_expr env a with
          | Some _ as t -> t
          | None -> literal_ty a
        in
        match (a_ty, type_of_expr env b) with
        | Some x, Some y -> IBool (types_equal x y)
        | _ -> raise Fail)
    | "variant_of", [ arg ] -> (
        match eval_expr env arg with
        | IRecord (Some path, _) -> (
            match List.rev (String.split_on_char '.' path) with
            | variant :: _ -> IStr variant
            | [] -> raise Fail)
        | _ -> raise Fail)
    | "is_error", [ arg ] ->
        ignore (eval_expr env arg);
        IBool false
    | "const_cast", [ arg ] ->
        (* Constness is type-level only; the value is unchanged.
           Whether the cast needed unsafe was decided by the
           checker. *)
        eval_expr env arg
    | ( ("is_zero_valid" | "is_any_bits_valid"),
        [ { Ast.edesc = Ast.Expr_type ty; _ } ] ) -> (
        match type_pred with
        | Some pred -> (
            match pred name ty with Some b -> IBool b | None -> raise Fail)
        | None -> raise Fail)
    | "splat", [ { Ast.edesc = Ast.Expr_type ty; _ }; x ] -> (
        match vec_shape_of_ty ty with
        | Some (lane, n) ->
            let v = tag_lane lane (eval_expr env x) in
            IVec (lane, List.init n (fun _ -> v))
        | None -> raise Fail)
    | "shuffle", [ a; b; mask ] -> (
        match (eval_expr env a, eval_expr env b, eval_expr env mask) with
        | IVec (lane, xs), IVec (_, ys), IArray indices ->
            CV.shuffle_vec (lane, xs) ys indices
        | _ -> raise Fail)
    | "select", [ mask; a; b ] -> (
        match (eval_expr env mask, eval_expr env a, eval_expr env b) with
        | IVec (_, ms), IVec (lane, xs), IVec (_, ys) ->
            CV.select_vec ms (lane, xs) ys
        | _ -> raise Fail)
    | ( ( "reduce_add" | "reduce_mul" | "reduce_min" | "reduce_max"
        | "reduce_and" | "reduce_or" | "reduce_xor" ),
        [ v ] ) -> (
        match eval_expr env v with
        | IVec (lane, elems) -> CV.reduce_vec name lane elems
        | _ -> raise Fail)
    | ("sqrt" | "fabs" | "ceil" | "floor" | "trunc" | "rint"), [ arg ] -> (
        match eval_expr env arg with
        | IFloat x ->
            IFloat
              (match name with
              | "sqrt" -> float_sqrt x
              | "fabs" -> float_fabs x
              | _ -> float_round_integral name x)
        | _ -> raise Fail)
    | "fma", [ a; b; c ] -> (
        match (eval_expr env a, eval_expr env b, eval_expr env c) with
        | IFloat x, IFloat y, IFloat z -> IFloat (float_fma x y z)
        | _ -> raise Fail)
    | _ -> raise Fail
  and eval_binary env op a b =
    match op with
    | Ast.Eq | Ast.Not_eq -> (
        match (type_of_expr env a, type_of_expr env b) with
        | Some x, Some y ->
            IBool
              (if op = Ast.Eq then types_equal x y else not (types_equal x y))
        | Some _, None | None, Some _ -> raise Fail
        | None, None -> eval_binary_value env op a b)
    | _ -> eval_binary_value env op a b
  and eval_binary_value env op a b =
    match op with
    | Ast.And -> (
        match eval_expr env a with
        | IBool false -> IBool false
        | IBool true -> eval_expr env b
        | IVec (lane, xs) -> (
            match eval_expr env b with
            | IVec (lane2, ys) -> CV.vec_binary op (lane, xs) (lane2, ys)
            | _ -> raise Fail)
        | IInt _ | IFloat _ | IStr _ | IArray _ | IRecord _ -> raise Fail)
    | Ast.Or -> (
        match eval_expr env a with
        | IBool true -> IBool true
        | IBool false -> eval_expr env b
        | IVec (lane, xs) -> (
            match eval_expr env b with
            | IVec (lane2, ys) -> CV.vec_binary op (lane, xs) (lane2, ys)
            | _ -> raise Fail)
        | IInt _ | IFloat _ | IStr _ | IArray _ | IRecord _ -> raise Fail)
    | _ -> (
        match (eval_expr env a, eval_expr env b) with
        | IVec (lane, xs), IVec (lane2, ys) ->
            CV.vec_binary op (lane, xs) (lane2, ys)
        | IVec (lane, xs), (IInt _ as count) when op = Ast.Shl || op = Ast.Shr
          ->
            IVec
              ( lane,
                List.map
                  (fun x -> tag_lane lane (CV.scalar_binary op x count))
                  xs )
        | x, y -> CV.scalar_binary op x y)
  and eval_block (env : env) (blk : Ast.block) : ivalue =
    (* Names bound in this block go out of scope at its end; assignments
       to outer names persist. *)
    let outer_depth = env_depth env in
    env_set_depth env (outer_depth + 1);
    let restore () = env_restore env outer_depth in
    let result = ref None in
    (try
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
                          bty;
                          binit = Some init;
                          _;
                        };
                    _;
                  } ->
                  env_bind env id.name
                    (tag_width (width_of_ast_ty bty) (eval_expr env init))
              | Ast.Stmt_assign
                  ( Ast.Target_expr
                      { Ast.edesc = Ast.Expr_name [ { Ast.name = "_"; _ } ]; _ },
                    Ast.Assign,
                    e ) ->
                  ignore (eval_expr env e)
              | Ast.Stmt_assign
                  ( Ast.Target_expr { Ast.edesc = Ast.Expr_name [ id ]; _ },
                    op,
                    e ) ->
                  let cur =
                    match env_lookup env id.name with
                    | Some v -> v
                    | None ->
                        fail_msg
                          ("`" ^ id.name
                         ^ "` has not been declared. Write `const " ^ id.name
                         ^ " = ...` for a value that never changes, or `var "
                         ^ id.name ^ " = ...` if it changes")
                  in
                  let rhs = eval_expr env e in
                  let binop_of_assign = function
                    | Ast.Assign -> None
                    | Ast.Assign_add -> Some Ast.Add
                    | Ast.Assign_sub -> Some Ast.Sub
                    | Ast.Assign_mul -> Some Ast.Mul
                    | Ast.Assign_div -> Some Ast.Div
                    | Ast.Assign_rem -> Some Ast.Rem
                    | Ast.Assign_bit_and -> Some Ast.Bit_and
                    | Ast.Assign_bit_or -> Some Ast.Bit_or
                    | Ast.Assign_bit_xor -> Some Ast.Bit_xor
                    | Ast.Assign_shl -> Some Ast.Shl
                    | Ast.Assign_shr -> Some Ast.Shr
                    | Ast.Assign_add_sat -> Some Ast.Add_sat
                    | Ast.Assign_sub_sat -> Some Ast.Sub_sat
                    | Ast.Assign_mul_sat -> Some Ast.Mul_sat
                  in
                  let next =
                    match (binop_of_assign op, cur, rhs) with
                    | None, IInt (_, Some w), IInt (n, _) ->
                        IInt (check_in_width w n, Some w)
                    | None, IVec (lane, _), IVec (lane2, elems) ->
                        IVec
                          ( (match lane with Some _ -> lane | None -> lane2),
                            List.map (tag_lane lane) elems )
                    | None, _, v -> v
                    | Some bop, IVec (lane, xs), IVec (lane2, ys) ->
                        CV.vec_binary bop (lane, xs) (lane2, ys)
                    | ( Some ((Ast.Shl | Ast.Shr) as bop),
                        IVec (lane, xs),
                        (IInt _ as count) ) ->
                        IVec
                          ( lane,
                            List.map
                              (fun x ->
                                tag_lane lane (CV.scalar_binary bop x count))
                              xs )
                    | Some bop, x, y -> CV.scalar_binary bop x y
                  in
                  env_assign env id.name next
              | Ast.Stmt_return (Some e) -> raise (Return (eval_expr env e))
              | Ast.Stmt_return None ->
                  raise (Return (IRecord (Some "void", [])))
              | Ast.Stmt_break (_, Some e) ->
                  raise (Break (Some (eval_expr env e)))
              | Ast.Stmt_break (_, None) -> raise (Break None)
              | Ast.Stmt_continue _ -> raise Continue
              | Ast.Stmt_for (_, pat, iter, body) -> (
                  match eval_expr env iter with
                  | IArray elems ->
                      List.iter
                        (fun elem ->
                          step ();
                          let loop_depth = env_depth env in
                          env_set_depth env (loop_depth + 1);
                          bind_pattern env pat elem;
                          (try ignore (eval_block env body)
                           with Continue -> ());
                          env_restore env loop_depth)
                        elems
                  | IStr str ->
                      (* Iterating a string yields its bytes as u8 in
                         comptime; runtime yields chars, which agree for
                         the ASCII range comptime code usually checks. *)
                      String.iter
                        (fun c ->
                          step ();
                          let loop_depth = env_depth env in
                          env_set_depth env (loop_depth + 1);
                          bind_pattern env pat
                            (IInt (Int64.of_int (Char.code c), Some "u8"));
                          (try ignore (eval_block env body)
                           with Continue -> ());
                          env_restore env loop_depth)
                        str
                  | _ -> raise Fail)
              | Ast.Stmt_assign
                  ( Ast.Target_expr
                      {
                        Ast.edesc =
                          Ast.Expr_index
                            ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, index);
                        _;
                      },
                    op,
                    e ) -> (
                  match (env_lookup env id.name, eval_expr env index) with
                  | Some (IVec (lane, elems)), IInt (i, _) ->
                      let i = Int64.to_int i in
                      if i < 0 || i >= List.length elems then
                        fail_msg
                          ("index " ^ string_of_int i
                         ^ " is out of bounds at compile time")
                      else
                        let rhs = eval_expr env e in
                        let value =
                          match op with
                          | Ast.Assign -> tag_lane lane rhs
                          | Ast.Assign_add ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Add (List.nth elems i) rhs)
                          | Ast.Assign_sub ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Sub (List.nth elems i) rhs)
                          | Ast.Assign_mul ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Mul (List.nth elems i) rhs)
                          | Ast.Assign_div ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Div (List.nth elems i) rhs)
                          | Ast.Assign_rem ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Rem (List.nth elems i) rhs)
                          | Ast.Assign_bit_and ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Bit_and (List.nth elems i)
                                   rhs)
                          | Ast.Assign_bit_or ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Bit_or (List.nth elems i)
                                   rhs)
                          | Ast.Assign_bit_xor ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Bit_xor (List.nth elems i)
                                   rhs)
                          | Ast.Assign_shl ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Shl (List.nth elems i) rhs)
                          | Ast.Assign_shr ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Shr (List.nth elems i) rhs)
                          | Ast.Assign_add_sat ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Add_sat (List.nth elems i)
                                   rhs)
                          | Ast.Assign_sub_sat ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Sub_sat (List.nth elems i)
                                   rhs)
                          | Ast.Assign_mul_sat ->
                              tag_lane lane
                                (CV.scalar_binary Ast.Mul_sat (List.nth elems i)
                                   rhs)
                        in
                        env_assign env id.name
                          (IVec
                             ( lane,
                               List.mapi
                                 (fun j old -> if j = i then value else old)
                                 elems ))
                  | Some (IArray elems), IInt (i, _) when op = Ast.Assign ->
                      let i = Int64.to_int i in
                      if i < 0 || i >= List.length elems then
                        fail_msg
                          ("index " ^ string_of_int i
                         ^ " is out of bounds at compile time")
                      else
                        let rhs = eval_expr env e in
                        env_assign env id.name
                          (IArray
                             (List.mapi
                                (fun j old -> if j = i then rhs else old)
                                elems))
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
                  match env_lookup env id.name with
                  | Some (IRecord (name, fields)) ->
                      let v = eval_expr env e in
                      let fields =
                        List.map
                          (fun (n, old) ->
                            if n = field.name then (n, v) else (n, old))
                          fields
                      in
                      env_assign env id.name (IRecord (name, fields))
                  | _ -> raise Fail)
              | Ast.Stmt_decl
                  {
                    Ast.idesc =
                      Ast.Item_binding { bpattern; binit = Some init; _ };
                    _;
                  } ->
                  bind_pattern env bpattern (eval_expr env init)
              | Ast.Stmt_decl _ | Ast.Stmt_assign _ | Ast.Stmt_defer _
              | Ast.Stmt_errdefer _ | Ast.Stmt_invalid ->
                  raise Fail)
            blk.bstmts
        with Break (Some v) -> result := Some v);
       restore ()
     with e ->
       restore ();
       raise e);
    match !result with Some v -> v | None -> IInt (0L, None)
  in
  try Ok (to_value (eval_expr (make_env ()) expr)) with
  | Fail_msg msg -> Error (Some msg)
  | Fail | Return _ | Break _ | Continue -> Error None

let eval ~consts ?const_widths ~fns ?layout ?offset ?type_pred ?type_eq
    ?vec_shape expr =
  match
    eval_result ~consts ?const_widths ~fns ?layout ?offset ?type_pred ?type_eq
      ?vec_shape expr
  with
  | Ok v -> Some v
  | Error _ -> None

let eval_int ~consts ?const_widths ~fns ?layout ?offset ?type_pred ?type_eq
    ?vec_shape expr =
  match
    eval ~consts ?const_widths ~fns ?layout ?offset ?type_pred ?type_eq
      ?vec_shape expr
  with
  | Some (VInt n) -> Some n
  | Some _ | None -> None
