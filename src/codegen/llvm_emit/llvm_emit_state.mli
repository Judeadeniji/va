open Va_mir

(** Shared emission state for one function. Mutable fields are local to a single
    [emit_fn] call; no top-level state (AGENTS 3.1). *)

type env = {
  ctx : Llvm_emit_type.ctx;
  strings : (string * string) list;
  local_fns : (string * Mir.fn) list;
  can_panic : string list;
  frame_push : string list;
  flag_set_blocks : (string * int) list;
  flag_set_fns : string list;
  source : (string * string) option;
  pending_defs : Buffer.t;
  mutable tramp_counter : int;
  debug : bool;
  sanitize_access : bool;
  sanitize_thread : bool;
  mutable dbg_next : int;
  mutable dbg_metas : (int * string) list;
  mutable prof_metas : (int * string) list;
  mutable panic_weights : int option;
}

type state = {
  env : env;
  fn : Mir.fn;
  buf : Buffer.t;
  mutable temp : int;
  mutable label : int;
  mutable aliases : (int * string) list;
  mutable origins : (int * string) list;
  mutable direct : (int * string) list;
  mutable cur_label : string;
  mutable cur_bid : int;
  mutable panic_edges : (int * string) list;
  mutable cur_span : Va_base.Span.t;
  mutable dbg_scope : int option;
  mutable entry_allocas : string list;
  mutable elide_origins : (int * string) list;
  escaped_slots : int list;
}

val create : env -> Mir.fn -> state
val dbg_meta : env -> string -> int

val panic_weights : env -> int
(** Metadata id of the shared cold-panic branch weights (1:1000), allocated once
    per module. Panic edges carry it so layout keeps the hot path straight-line;
    frame push/pop machinery is hot and never marked cold. *)

val line_col_of : env -> Va_base.Span.t -> int * int
val line : state -> string -> unit
val fresh : state -> string
val fresh_label : state -> string -> string
val operand : state -> Mir.value -> string
val ty : state -> Mir.ty -> string
val zero : state -> Mir.ty -> string

val emit_store : state -> Mir.ty -> string -> string -> unit
(** [emit_store st ty operand ptr]: store [operand] of type [ty] at [ptr]. A
    large zero aggregate goes through [llvm.memset] instead of one giant
    [store ... zeroinitializer], which crashes llc. *)

val string_global : state -> string -> string * int

val fn_name_args : state -> string
(** [ptr @..., i<bits> len] arguments naming the current function. *)

val emit_panic_loc : state -> unit

val panic_set : state -> string -> unit
(** Emit a call recording a panic with the given message. *)

val propagate : state -> unit
(** Emit panic propagation: print+exit 101 in [main], else return zero. *)

val panic_branch : state -> int option -> string -> unit
(** Branch to a fresh panic block (set message, then unwind/propagate) or fall
    through to the returned continuation label. Caller emits the condition
    branch itself via [branch_on]. *)

val branch_on_with : state -> string -> int option -> (unit -> unit) -> unit
(** Like [branch_on], but the callback emits the panic-recording call in the
    panic block, for messages built from runtime values. *)

val branch_on : state -> string -> int option -> string -> unit
(** [branch_on st cond unwind msg]: if [cond] panic with [msg] following
    [unwind], else continue in a fresh block. *)

val flag_may_be_set : state -> bool
(** The panic flag may already be set at this point: defer/unwind blocks and
    every function reachable from them. Only there does a call need the
    before-call flag load; elsewhere the flag is clear on entry. *)

val call_panic_check : state -> string option -> int option -> unit
(** After a VA call: if the panic flag transitioned to set (or is set now, when
    [was_clear] is [None] because it was provably clear before), follow [unwind]
    or propagate. *)

val flag_set_context : Mir.fn list -> (string * int) list * string list
(** Blocks that execute with the panic flag possibly set (unwind cleanup
    regions) and functions reachable from them, which may be entered with the
    flag set. *)

val is_magic_fn : string list -> Mir.value -> bool
(** Compiler-intercepted builtin (thread/backdrop/os.errno), scoped by receiver
    type for bare method names. *)

val fn_target_symbol : env -> string list -> string

val fn_thunk_symbol : env -> string list -> Mir.value -> string
(** Env-first thunk symbol for a named function used as a value. *)

val resolve_local_name : (string * Mir.fn) list -> string list -> string option
(** Local function name a [Fn_ref] path resolves to, if any. *)

val can_panic_fns : Llvm_emit_type.ctx -> Mir.fn list -> string list
(** Names of local functions that can set the panic flag, directly or through a
    call. Calls to a function outside the set need no panic-flag check. *)

val frame_push_fns : Llvm_emit_type.ctx -> Mir.fn list -> string list
(** Names of local functions that record a backtrace frame: every can-panic
    function in debug builds; in release builds only directly-panicking
    functions and entry roots, so pure forwarding frames are omitted. *)

val entry_alloca : state -> string -> string
(** Fresh slot allocated in the function's entry block. *)
