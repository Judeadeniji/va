(** Provenance dataflow state and result provenance for escape checking. *)

module IntMap : Map.S with type key = int

type state = {
  slots : Mir.provenance IntMap.t;
  values : Mir.provenance IntMap.t;
  addr_slots : int IntMap.t;
  slot_addr : int IntMap.t;
  fn_ids : string list IntMap.t;
  slot_fn : string list IntMap.t;
  origin_slots : (int * int) list IntMap.t;
  external_values : bool IntMap.t;
  external_slots : bool IntMap.t;
  alias_slots : int list IntMap.t;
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

val origins_of : state -> Mir.value -> (int * int) list
val is_external : state -> Mir.value -> bool

val result_origin_external :
  string list IntMap.t ->
  int list Escape_summary.summaries ->
  state ->
  Mir.instr ->
  (int * int) list * bool

val apply_out_pairs :
  report:(Mir.provenance -> string -> unit) ->
  (int * int) list Escape_summary.summaries ->
  string list option ->
  Mir.value list ->
  state ->
  state

val taint_origins : state -> (int * int) list -> Mir.provenance -> state
val record_alias : state -> int -> (int * int) list -> state

val taint_closure_call :
  Mir.type_decl list ->
  string list option ->
  Mir.value ->
  Mir.value list ->
  state ->
  state
