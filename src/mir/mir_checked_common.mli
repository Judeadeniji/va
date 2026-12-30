(** Shared types and block builder for checked-loop versioning. *)

val i64_ty : Va_hir.Hir.ty
val usize_ty : Va_hir.Hir.ty
val bool_ty : Va_hir.Hir.ty

type ctx = {
  mutable next_vid : int;
  mutable next_bid : int;
  mutable next_sid : int;
  span : Va_base.Span.t;
}

val fresh_value : ctx -> Va_hir.Hir.ty -> string -> Mir.value
val fresh_bid : ctx -> int

type builder = { ctx : ctx; mutable instrs : Mir.instr list }

val emit : builder -> Va_hir.Hir.ty -> string -> Mir.instr_desc -> Mir.value
val emit_unit : builder -> Mir.instr_desc -> unit
val const_i64 : builder -> Int64.t -> Mir.value
val const_usize : builder -> int -> Mir.value
val const_bool : builder -> bool -> Mir.value

val bin :
  builder ->
  Va_syntax.Ast.binop ->
  Va_hir.Hir.ty ->
  Mir.value ->
  Mir.value ->
  Mir.value

val load_slot : builder -> Mir.slot -> Mir.value
val slice_len : builder -> Mir.value -> Mir.value
val block : int -> string -> Mir.instr list -> Mir.terminator_desc -> Mir.block
val defs_of : Mir.fn -> (int * Mir.instr) list
val def_of : (int * Mir.instr) list -> Mir.value -> Mir.instr option
val load_slot_of : (int * Mir.instr) list -> Mir.value -> Mir.slot option
val const_of : (int * Mir.instr) list -> Mir.value -> Int64.t option

type loop = {
  header : Mir.block;
  body : Mir.block;
  step : Mir.block;
  exit_bid : int;
  pred_bid : int;
  index_slot : Mir.slot;
  src_slot : Mir.slot;
  i_slot : Mir.slot;
}

type shape =
  | Sum of { acc_slot : Mir.slot; elem_ty : Va_hir.Hir.ty; add_vid : int }
  | Map of {
      dst_slot : Mir.slot;
      lo : Int64.t;
      hi : Int64.t;
      op_vids : int list;
    }

val int_bits : Va_hir.Hir.ty -> int option
