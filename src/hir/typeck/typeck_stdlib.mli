(** Known standard-library surface for HIR checking (D-STD-10). *)

val builtin_type_names : string list
val builtin_member_ty : string -> Hir.ty option
val module_member_ty : string -> string -> Hir.ty option

val method_ty :
  struct_fields:(Typeck_state.ctx -> string list -> Hir.field list option) ->
  Typeck_state.ctx ->
  Hir.ty ->
  string ->
  Hir.ty option
(** Vtable/JoinHandle/slice method and field lookup. Struct field lookup is
    passed in to keep this table independent of declaration registries. *)
