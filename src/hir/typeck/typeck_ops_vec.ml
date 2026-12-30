open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let expected_args name ty_arg expected =
  match name with
  | "vec_load" -> Some [ None; Some (Hir.Ty_int Hir.Usize) ]
  | "vec_store" -> Some [ None; Some (Hir.Ty_int Hir.Usize); None ]
  | "shuffle" -> Some [ None; None; None ]
  | "reduce_add" | "reduce_mul" | "reduce_min" | "reduce_max" | "reduce_and"
  | "reduce_or" | "reduce_xor" ->
      Some [ None ]
  | "select" -> Some [ None; expected; expected ]
  | "splat" -> (
      match ty_arg with
      | Some (Hir.Ty_vec (lane, _)) -> Some [ Some lane ]
      | _ -> None)
  | _ ->
      ignore expected;
      None

let arity ctx span name expected_n got =
  error ctx "E0318" span
    (Printf.sprintf "@%s takes %d argument(s), got %d" name expected_n got)

let check_offset ctx span name (off : Hir.expr) =
  if not (T.is_int off.ety) then
    error ctx "E0318" off.espan
      (Printf.sprintf "@%s offset must be an integer, got %s" name
         (Hir_pp.ty_to_string off.ety))

let check_load ctx span ty_arg (hargs : Hir.expr list) =
  match (ty_arg, hargs) with
  | Some (Hir.Ty_vec (lane, _) as vty), [ xs; off ] ->
      (match xs.ety with
      | Hir.Ty_slice (elem, _) ->
          if not (T.ty_equal elem lane) then
            error ctx "E0318" xs.espan
              (Printf.sprintf
                 "@vec_load(%s, xs, offset) needs xs to be a slice of %s, got \
                  %s"
                 (Hir_pp.ty_to_string vty) (Hir_pp.ty_to_string lane)
                 (Hir_pp.ty_to_string xs.ety))
      | _ ->
          error ctx "E0318" xs.espan
            (Printf.sprintf
               "@vec_load loads from a slice: @vec_load(%s, xs, offset) where \
                xs is []%s or []const %s, got %s"
               (Hir_pp.ty_to_string vty) (Hir_pp.ty_to_string lane)
               (Hir_pp.ty_to_string lane)
               (Hir_pp.ty_to_string xs.ety)));
      check_offset ctx span "vec_load" off;
      (vty, None, hargs)
  | Some _, [ _; _ ] ->
      error ctx "E0318" span
        "@vec_load takes a vector type first, for example @vec_load(vec(f32, \
         4), xs, 0)";
      (Hir.Ty_invalid, None, hargs)
  | _ ->
      arity ctx span "vec_load" 3 (List.length hargs + 1);
      (Hir.Ty_invalid, None, hargs)

let check_store ctx span (hargs : Hir.expr list) =
  match hargs with
  | [ xs; off; v ] ->
      (match (xs.ety, v.ety) with
      | Hir.Ty_slice (elem, is_const), Hir.Ty_vec (lane, _) ->
          if is_const then
            error ctx "E0318" xs.espan
              (Printf.sprintf
                 "cannot store into a read-only slice: @vec_store needs []%s, \
                  got %s"
                 (Hir_pp.ty_to_string elem)
                 (Hir_pp.ty_to_string xs.ety))
          else if not (T.ty_equal elem lane) then
            error ctx "E0318" v.espan
              (Printf.sprintf
                 "@vec_store(xs, offset, v) needs v to be a vector of %s lanes \
                  to match %s, got %s"
                 (Hir_pp.ty_to_string elem)
                 (Hir_pp.ty_to_string xs.ety)
                 (Hir_pp.ty_to_string v.ety))
      | Hir.Ty_slice _, _ ->
          error ctx "E0318" v.espan
            (Printf.sprintf
               "@vec_store stores a vector value, for example @vec_store(xs, \
                0, vec(f32, 4) { 1.0, 2.0, 3.0, 4.0 }), got %s"
               (Hir_pp.ty_to_string v.ety))
      | _ ->
          error ctx "E0318" xs.espan
            (Printf.sprintf
               "@vec_store stores into a slice: @vec_store(xs, offset, v) \
                where xs is []T, got %s"
               (Hir_pp.ty_to_string xs.ety)));
      check_offset ctx span "vec_store" off;
      (Hir.Ty_void, None, hargs)
  | _ ->
      arity ctx span "vec_store" 3 (List.length hargs);
      (Hir.Ty_invalid, None, hargs)

let check_shuffle ctx span original_args (hargs : Hir.expr list) =
  match (original_args, hargs) with
  | [ _; _; mask_ast ], [ a; b; _mask ] -> (
      match (a.ety, b.ety) with
      | Hir.Ty_vec (lane, n), Hir.Ty_vec (lane2, n2) -> (
          if not (T.ty_equal lane lane2 && n = n2) then
            error ctx "E0318" span
              (Printf.sprintf
                 "@shuffle takes two vectors of the same type, got %s and %s"
                 (Hir_pp.ty_to_string a.ety)
                 (Hir_pp.ty_to_string b.ety));
          let reported = ref false in
          let indices =
            match
              Typeck_comptime.eval_result ~consts:ctx.comptime_consts
                ~const_widths:ctx.const_widths ~fns:ctx.comptime_fns mask_ast
            with
            | Ok (Typeck_comptime.VArray values) ->
                let rec go acc = function
                  | [] -> Some (List.rev acc)
                  | Typeck_comptime.VInt v :: rest
                    when v >= -1L && v <= Int64.of_int ((2 * n) - 1) ->
                      go (Int64.to_int v :: acc) rest
                  | Typeck_comptime.VInt v :: _ ->
                      reported := true;
                      error ctx "E0318" mask_ast.espan
                        (Printf.sprintf
                           "@shuffle lane index %s is out of range: use -1 for \
                            a zero lane or an index from 0 to %d"
                           (Int64.to_string v)
                           ((2 * n) - 1));
                      None
                  | _ -> None
                in
                go [] values
            | _ -> None
          in
          match indices with
          | Some indices ->
              let m = List.length indices in
              if m < 2 || m > 64 || m land (m - 1) <> 0 then (
                error ctx "E0318" mask_ast.espan
                  (Printf.sprintf
                     "vector lane count must be a power of two between 2 and \
                      64, got %d"
                     m);
                (Hir.Ty_invalid, None, [ a; b ]))
              else
                ( Hir.Ty_vec (lane, m),
                  Some (String.concat "," (List.map string_of_int indices)),
                  [ a; b ] )
          | None ->
              if not !reported then
                error ctx "E0318" mask_ast.espan
                  "@shuffle mask must be a compile-time list of lane indices, \
                   for example @shuffle(a, b, [0, 5, -1, 2])";
              (Hir.Ty_invalid, None, [ a; b ]))
      | _ ->
          error ctx "E0318" span
            (Printf.sprintf
               "@shuffle takes two vectors and a lane mask, for example \
                @shuffle(a, b, [0, 5, -1, 2]), got %s and %s"
               (Hir_pp.ty_to_string a.ety)
               (Hir_pp.ty_to_string b.ety));
          (Hir.Ty_invalid, None, [ a; b ]))
  | _ ->
      arity ctx span "shuffle" 3 (List.length hargs);
      (Hir.Ty_invalid, None, hargs)

let check_select ctx span (hargs : Hir.expr list) =
  match hargs with
  | [ mask; a; b ] -> (
      match (mask.ety, a.ety, b.ety) with
      | ( Hir.Ty_vec (Hir.Ty_bool, n),
          Hir.Ty_vec (lane, n2),
          Hir.Ty_vec (lane2, n3) )
        when n = n2 && n = n3 && T.ty_equal lane lane2 ->
          (a.ety, None, hargs)
      | _ ->
          error ctx "E0318" span
            (Printf.sprintf
               "@select takes a vec(bool, N) mask and two vec(T, N) values \
                with the same lane count, got %s, %s, and %s"
               (Hir_pp.ty_to_string mask.ety)
               (Hir_pp.ty_to_string a.ety)
               (Hir_pp.ty_to_string b.ety));
          (Hir.Ty_invalid, None, hargs))
  | _ ->
      arity ctx span "select" 3 (List.length hargs);
      (Hir.Ty_invalid, None, hargs)

let check_reduce ctx span name (hargs : Hir.expr list) =
  match hargs with
  | [ v ] -> (
      match v.ety with
      | Hir.Ty_vec (lane, _) ->
          let ok, requirement =
            match name with
            | "reduce_add" | "reduce_mul" | "reduce_min" | "reduce_max" ->
                (T.is_numeric lane, "numeric")
            | _ -> (T.is_int lane || lane = Hir.Ty_bool, "integer or bool")
          in
          if not ok then
            error ctx "E0318" span
              (Printf.sprintf "@%s takes a vector of %s lanes, got %s" name
                 requirement
                 (Hir_pp.ty_to_string v.ety));
          (lane, None, hargs)
      | _ ->
          error ctx "E0318" span
            (Printf.sprintf "@%s takes one vector, for example @%s(v), got %s"
               name name
               (Hir_pp.ty_to_string v.ety));
          (Hir.Ty_invalid, None, hargs))
  | _ ->
      arity ctx span name 1 (List.length hargs);
      (Hir.Ty_invalid, None, hargs)

let check ctx span name ty_arg original_args hargs =
  match name with
  | "vec_load" -> Some (check_load ctx span ty_arg hargs)
  | "vec_store" -> Some (check_store ctx span hargs)
  | "shuffle" -> Some (check_shuffle ctx span original_args hargs)
  | "select" -> Some (check_select ctx span hargs)
  | "reduce_add" | "reduce_mul" | "reduce_min" | "reduce_max" | "reduce_and"
  | "reduce_or" | "reduce_xor" ->
      Some (check_reduce ctx span name hargs)
  | _ -> None
