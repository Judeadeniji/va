type 'a summaries
(** Indexed summary table: exact full function name (including any
    generic-instantiation suffix), then last segment with colliding entries
    merged conservatively. *)

val lookup_summary : 'a summaries -> string list -> 'a option

type tables = {
  ret : int list summaries;
  out : (int * int) list summaries;
  global : int list summaries;
  unknown : int list summaries;
}
(** The four interprocedural summaries: parameter indices flowing into the
    return value, (source, destination) store pairs, parameter indices stored
    into a module global, and parameter indices forwarded to a callee not proven
    borrow-only. *)

val compute : Mir.type_decl list -> Mir.fn list -> tables
(** Compute all four summaries together to a fixpoint. *)
