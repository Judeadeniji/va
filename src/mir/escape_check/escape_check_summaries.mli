(** Interprocedural provenance summaries for escape checking. *)

type t = {
  summaries : int list Escape_summary.summaries;
  out_summaries : (int * int) list Escape_summary.summaries;
  global_summaries : int list Escape_summary.summaries;
  unknown_summaries : int list Escape_summary.summaries;
  scope_bodies : string list;
}

val compute : Mir.module_ -> t

val exempt_and_spawn_args : Mir.fn -> int list * int list
(** Closure values handed to [thread.scope] or joined [thread.parallel_chunks]
    workers, and [thread.spawn] argument values, traced through local slots. *)
