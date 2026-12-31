open Va_base
open Va_hir

(** SSA construction state for HIR -> MIR lowering. One state per function; all
    mutability is local to the lowering run (no global state, AGENTS.md section
    3.1). Owns block building, lexical scopes (HIR names carry no unique ids, so
    shadowing is resolved by scope stack discipline), and the defer/errdefer
    registry whose cleanup chains are materialised on every exit edge (D-CTL-6,
    D-ERR-13). *)

type defer_entry = {
  did : int;
  dexpr : Hir.expr;
  derr : bool;
  ddepth : int;
  dcaptures : (string * Mir.slot) list;
}

type loop_ctx = {
  llabel : string option;
  lbreak : int;
  lcontinue : int;
  ldefer_count : int;
  lbreak_ty : Hir.ty;
}

type block_builder = {
  bid : int;
  bname : string;
  bparams : Mir.value list;
  mutable binstrs_rev : Mir.instr list;
  mutable bterm : Mir.terminator option;
}

type ops = {
  expr : state -> Hir.expr -> Mir.value;
  block_value : state -> Hir.block -> Mir.value;
  lift_closure :
    state ->
    Hir.fn_ty ->
    (string * Hir.ty * bool) list ->
    (string * Hir.ty) list ->
    Hir.block ->
    Span.t ->
    string;
  control : state -> Hir.expr -> Mir.value;
}
(** Callbacks into expression/block lowering, tied by the facade to avoid a
    module cycle (same pattern as the parser). *)

and state = {
  target : Target.t;
  mutable next_vid : int;
  mutable next_bid : int;
  mutable next_sid : int;
  mutable next_did : int;
  mutable blocks_rev : block_builder list;
  mutable current : block_builder;
  mutable scopes : (string * Mir.slot) list list;
  mutable depth : int;
  mutable defers : defer_entry list;
  mutable loops : loop_ctx list;
  mutable slots_rev : Mir.slot list;
  mutable lifted_rev : Mir.fn list;
  mutable closure_count : int;
  mutable next_closure_scope : bool;
  fn_name : string;
  ret_ty : Hir.ty;
  decls : Mir.type_decl list;
  fn_names : string list;
  global_names : string list;
  mutable unwind_cache : (int list * int) list;
  mutable ops_ref : ops option;
}

val create :
  target:Target.t ->
  ret_ty:Hir.ty ->
  fn_names:string list ->
  global_names:string list ->
  ?decls:Mir.type_decl list ->
  ?fn_name:string ->
  unit ->
  state

val fresh_value :
  state -> string -> Hir.ty -> Span.t -> Mir.provenance -> Mir.value

val new_block : state -> string -> Mir.value list -> block_builder
val switch_to : state -> block_builder -> unit
val current_id : state -> int
val is_terminated : state -> bool

val ensure_open : state -> Span.t -> unit
(** If the current block is terminated, start a fresh (unreachable) block so
    following code is still lowered and can be flagged by flow analysis
    (D-CTL-7) instead of being silently dropped. *)

val emit : state -> Mir.instr_desc -> Span.t -> unit

val emit_value :
  state ->
  string ->
  Hir.ty ->
  Mir.provenance ->
  Mir.instr_desc ->
  Span.t ->
  Mir.value

val terminate : state -> Mir.terminator_desc -> Span.t -> unit
val jump_to : state -> block_builder -> Mir.value list -> Span.t -> unit
val push_scope : state -> unit
val pop_scope : state -> unit
val bind : state -> string -> Mir.slot -> unit
val lookup : state -> string -> Mir.slot option

val new_slot : state -> string -> Hir.ty -> Span.t -> Mir.slot
(** Creates the slot and emits its [Alloca] in the current block. *)

val register_defer : state -> Hir.expr -> bool -> unit
val defer_snapshot : state -> defer_entry list
val static_error_form : state -> Mir.value -> bool option

val cleanup_then :
  ops ->
  state ->
  error:bool ->
  entries:defer_entry list ->
  Mir.terminator_desc ->
  Span.t ->
  unit
(** Materialise cleanup for [entries] (LIFO; errdefers only when [error]) in the
    current block, ending with the given terminator. Return values are evaluated
    before this is called (D-MEM-11). *)

val unwind_target : ops -> state -> int option
(** Panic cleanup block for the current defer stack, if any defers are
    registered. Cached per defer-stack snapshot. *)

val set_unwind_ops : state -> ops -> unit
(** Builder needs expression lowering to materialise cleanup chains for
    [iunwind] edges during [emit]; the facade ties the knot once per function.
*)

val finish_blocks : state -> Mir.block list
val finish_slots : state -> Mir.slot list
