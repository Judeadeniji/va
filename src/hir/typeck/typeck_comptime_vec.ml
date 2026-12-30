module Ast = Va_syntax.Ast

(** Vector values in the compile-time evaluator: elementwise operations, masks,
    shuffle, select, and the fixed pairwise reduction tree, with the same
    overflow, saturating, NaN, and signed-zero rules as the runtime operations.
*)

open Typeck_comptime_arith
open Typeck_comptime_env

let lane_zero lane sample =
  match (lane, sample) with
  | Some "bool", _ | _, Some (IBool _) -> IBool false
  | Some ("f32" | "f64"), _ | _, Some (IFloat _) -> IFloat 0.0
  | _ -> IInt (0L, lane)

(* One scalar lane operation, with the checked overflow, wrapping,
   and saturating rules of the runtime operation. *)
let scalar_binary op x y =
  match (x, y) with
  | IInt (a, wx), IInt (b, wy) -> int_binary op (a, wx) (b, wy)
  | IFloat a, IFloat b -> (
      match op with
      | Ast.Add -> IFloat (a +. b)
      | Ast.Sub -> IFloat (a -. b)
      | Ast.Mul -> IFloat (a *. b)
      | Ast.Div -> IFloat (a /. b)
      | Ast.Rem -> IFloat (mod_float a b)
      | Ast.Eq -> IBool (a = b)
      | Ast.Not_eq -> IBool (a <> b)
      | Ast.Lt -> IBool (a < b)
      | Ast.Le -> IBool (a <= b)
      | Ast.Gt -> IBool (a > b)
      | Ast.Ge -> IBool (a >= b)
      | _ -> raise Fail)
  | IBool a, IBool b -> (
      match op with
      | Ast.Eq -> IBool (a = b)
      | Ast.Not_eq -> IBool (a <> b)
      | Ast.Bit_and | Ast.And -> IBool (a && b)
      | Ast.Bit_or | Ast.Or -> IBool (a || b)
      | Ast.Bit_xor -> IBool (a <> b)
      | _ -> raise Fail)
  | IStr a, IStr b -> (
      match op with
      | Ast.Eq -> IBool (a = b)
      | Ast.Not_eq -> IBool (a <> b)
      | Ast.Add -> IStr (a ^ b)
      | _ -> raise Fail)
  | _ -> raise Fail

let is_comparison = function
  | Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge -> true
  | _ -> false

(* Elementwise vector operation. Comparisons produce a mask;
   [&&]/[||] on masks are elementwise with no short-circuit (both
   operands are already evaluated by the caller). *)
let vec_binary op (lane, xs) (lane2, ys) =
  if List.length xs <> List.length ys then raise Fail
  else
    let result_lane =
      if is_comparison op then Some "bool"
      else match lane with Some _ -> lane | None -> lane2
    in
    IVec
      ( result_lane,
        List.map2 (fun x y -> tag_lane result_lane (scalar_binary op x y)) xs ys
      )

let vec_unary op lane elems =
  match op with
  | Ast.Neg ->
      IVec
        ( lane,
          List.map
            (fun elem ->
              tag_lane lane
                (match elem with
                | IInt (n, width) ->
                    if n = Int64.min_int then
                      fail_msg "integer overflow in compile-time negation"
                    else
                      let r = Int64.neg n in
                      IInt
                        ( (match width with
                          | Some w -> check_in_width w r
                          | None -> r),
                          width )
                | IFloat f -> IFloat (-.f)
                | _ -> raise Fail))
            elems )
  | Ast.Not ->
      IVec
        ( lane,
          List.map (function IBool b -> IBool (not b) | _ -> raise Fail) elems
        )
  | Ast.Bit_not ->
      IVec
        ( lane,
          List.map
            (fun elem ->
              tag_lane lane
                (match elem with
                | IInt (n, width) ->
                    IInt
                      ( (match width with
                        | Some w -> wrap_in_width w (Int64.lognot n)
                        | None -> Int64.lognot n),
                        width )
                | _ -> raise Fail))
            elems )
  | _ -> raise Fail

let shuffle_vec (lane, xs) ys indices =
  let n = List.length xs in
  let sample = match xs with x :: _ -> Some x | [] -> None in
  IVec
    ( lane,
      List.map
        (function
          | IInt (i, _) when i = -1L -> lane_zero lane sample
          | IInt (i, _) when i >= 0L && i < Int64.of_int n ->
              List.nth xs (Int64.to_int i)
          | IInt (i, _) when i >= Int64.of_int n && i < Int64.of_int (2 * n) ->
              List.nth ys (Int64.to_int i - n)
          | IInt (i, _) ->
              fail_msg
                ("@shuffle lane index " ^ Int64.to_string i
               ^ " is out of range: use -1 for a zero lane or an index from 0 \
                  to "
                ^ string_of_int ((2 * n) - 1))
          | _ -> raise Fail)
        indices )

let select_vec ms (lane, xs) ys =
  if List.length ms <> List.length xs || List.length xs <> List.length ys then
    raise Fail
  else
    IVec
      ( lane,
        List.map2
          (fun (m, x) y ->
            match m with IBool true -> x | IBool false -> y | _ -> raise Fail)
          (List.combine ms xs) ys )

(* Fixed pairwise tree, adjacent pairs level by level, exactly the
   runtime reduction: an integer node that overflows fails here, a
   float node rounds once (f32 lanes at f32), and min/max propagate
   NaN and keep the signed-zero rule. *)
let reduce_vec name lane elems =
  let node x y =
    tag_lane lane
      (match name with
      | "reduce_add" -> scalar_binary Ast.Add x y
      | "reduce_mul" -> scalar_binary Ast.Mul x y
      | "reduce_and" -> scalar_binary Ast.Bit_and x y
      | "reduce_or" -> scalar_binary Ast.Bit_or x y
      | "reduce_xor" -> scalar_binary Ast.Bit_xor x y
      | "reduce_min" | "reduce_max" -> (
          let want_min = name = "reduce_min" in
          match (x, y) with
          | IFloat a, IFloat b ->
              if Float.is_nan a then IFloat a
              else if Float.is_nan b then IFloat b
              else if a = b then
                let a_neg = Float.copy_sign 1.0 a < 0.0 in
                let b_neg = Float.copy_sign 1.0 b < 0.0 in
                if want_min then IFloat (if a_neg || b_neg then -0.0 else 0.0)
                else IFloat (if a_neg && b_neg then -0.0 else 0.0)
              else if want_min then IFloat (min a b)
              else IFloat (max a b)
          | IInt (a, w), IInt (b, _) ->
              IInt ((if want_min then min a b else max a b), w)
          | _ -> raise Fail)
      | _ -> raise Fail)
  in
  let rec level = function
    | [] -> raise Fail
    | [ x ] -> x
    | xs ->
        let rec pairs acc = function
          | a :: b :: rest -> pairs (node a b :: acc) rest
          | [ a ] -> List.rev (a :: acc)
          | [] -> List.rev acc
        in
        level (pairs [] xs)
  in
  level elems
