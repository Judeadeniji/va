(** Provenance dataflow state and result provenance for escape checking. *)

module IntMap : Map.S with type key = int

type state = {
  slots : Mir.provenance IntMap.t;
  values : Mir.provenance IntMap.t;
  addr_slots : int IntMap.t;
  slot_addr : int IntMap.t;
  fn_ids : string list IntMap.t;
  slot_fn : string list IntMap.t;
  scope_depth : int;
}

val empty_state : state
val join_prov : Mir.provenance -> Mir.provenance -> Mir.provenance
val slot_prov : state -> int -> Mir.provenance
val value_prov : state -> Mir.value -> Mir.provenance
val set_slot : state -> int -> Mir.provenance -> state
val set_value : state -> Mir.value -> Mir.provenance -> state
val join_state : state -> state -> state
val state_equal : state -> state -> bool
val prov_depth : Mir.provenance -> int option

val result_prov :
  Mir.type_decl list ->
  string list list ->
  string list IntMap.t ->
  int list Escape_summary.summaries ->
  state ->
  Mir.instr ->
  Mir.value ->
  Mir.provenance
