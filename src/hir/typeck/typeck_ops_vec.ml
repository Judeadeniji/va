open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let expected_args name ty_arg expected =
  match name with
  | "vec_load" -> Some [ None; Some (Hir.Ty_int Hir.Usize) ]
  | "vec_store" -> Some [ None; Some (Hir.Ty_int Hir.Usize); None ]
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

let check ctx span name ty_arg _original_args hargs =
  match name with
  | "vec_load" -> Some (check_load ctx span ty_arg hargs)
  | "vec_store" -> Some (check_store ctx span hargs)
  | _ -> None
