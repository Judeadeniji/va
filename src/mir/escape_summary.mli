type 'a summaries
(** Indexed summary table: exact qualified name, then last segment. *)

val summaries_of_list : (string * 'a) list -> 'a summaries
(** First entry wins, as with the association list it replaces. *)

val lookup_summary : 'a summaries -> string list -> 'a option
val is_mem_allocation_name : string -> bool
val summary_of : Mir.type_decl list -> int list summaries -> Mir.fn -> int list

val out_summary_of :
  Mir.type_decl list -> (int * int) list summaries -> Mir.fn -> (int * int) list

val global_escape_of :
  Mir.type_decl list -> int list summaries -> Mir.fn -> int list

val unknown_summary_of :
  Mir.type_decl list -> int list summaries -> Mir.fn -> int list
