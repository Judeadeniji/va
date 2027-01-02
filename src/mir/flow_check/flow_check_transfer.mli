open Va_base
open Va_hir

(* [oid] identifies one obligation across its copies (loads, stores,
   extracts): finished/covered suppression keys on it, never on the
   span alone, because sibling obligations can share a span (two
   handles destructured from one pattern). *)
type obligation = {
  oid : string;
  ospan : Span.t;
  oname : string;
  oty : Hir.ty;
  odepth : int;
}

type oblig_state =
  | No_oblig
  | Live of obligation
  | Maybe_live of obligation
  | Consumed

type init_state = Init | Uninit | Maybe_init
type defer_kind = Not_deferred | Deferred | Errdeferred | Cleanup_deferred

type slot_state = {
  init : init_state;
  oblig : oblig_state;
  deferred : defer_kind;
  pinned : bool;
}

type state = {
  slots : (int * slot_state) list;
  values : (int * oblig_state) list;
  origins : (int * int) list;
  global_addrs : int list;
  addr_slots : (int * int) list;
  addr_fields : (int * (int * string * Hir.ty)) list;
  slot_depths : (int * int) list;
  scope_depth : int;
  taken : (int * string * bool) list;
  extracted : (int * (int * string * oblig_state * Hir.ty)) list;
  value_taken : (int * string list) list;
  finished : string list;
  covered : string list;
  zero_values : int list;
  defer_links : (int * int) list;
  (* Conditional transfers: an insertion that can fail hands the
     element back to the caller's binding on the failure edge and
     consumes it on the success edge. Keyed by the result value id;
     [c_result_slot] records where the result was stored so a load
     of that slot resolves the same transfer. *)
  conditionals : conditional list;
}

and conditional = {
  c_result : int;
  c_result_slot : int option;
  c_slot : int;
  c_oblig : obligation;
  c_bool : bool;
  c_span : Span.t;
  c_resolved : bool;
}

type ctx = {
  fn_refs : (int * string list) list;
  decls : Mir.type_decl list;
  mc : Hir.must_consume_decl list;
  module_name : string;
  collect : bool;
  mutable diags : Diagnostic.t list;
  out_params : (string * int list) list;
  borrow_receiver : bool;
  container_internal : bool;
  param_values : int list;
  borrow_loads : int list;
  borrow_extracts : int list;
}

val borrows_handle : string list -> string -> int -> Hir.ty -> bool
val empty_state : state
val slot_state : state -> int -> slot_state
val set_value : state -> Mir.value -> oblig_state -> state
val value_oblig : state -> Mir.value -> oblig_state
val join_state : state -> state -> state
val state_equal : state -> state -> bool
val diag : string -> Span.t -> string -> Diagnostic.t
val pin_diag : Span.t -> string -> Hir.ty -> Diagnostic.t
val storage_diag : Span.t -> string -> Hir.ty -> Diagnostic.t
val ty_name : Hir.ty -> string
val report : ctx -> Diagnostic.t -> unit
val transfer_instr : ctx -> state -> Mir.instr -> state
val discharge_value_id : state -> int -> state
val return_covers_slot : ctx -> state -> int -> int -> bool

val conditional_op_of_name : string -> (int * bool) option
val resolve_conditional : state -> int -> bool -> state
