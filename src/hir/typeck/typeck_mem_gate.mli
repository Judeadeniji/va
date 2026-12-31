open Typeck_state

(** Memory validity classification and the [mem] call-site gates.

    [zero_valid] decides whether all-zero bytes are a valid value of a type (the
    [@is_zero_valid] intrinsic and the safe zeroing helpers). [any_bits_valid]
    decides whether every bit pattern is a valid value (the [@is_any_bits_valid]
    intrinsic and safe byte reinterpretation). [no_padding] decides whether a
    type's representation contains no padding bytes, so viewing it as bytes
    cannot expose uninitialized padding.

    [Unknown] means the type cannot be classified here, typically a type
    parameter in a template body; gates defer to the instantiation, where the
    concrete type is classified. *)

type verdict = Valid | Invalid of string | Unknown

val zero_valid : ctx -> Hir.ty -> verdict
val any_bits_valid : ctx -> Hir.ty -> verdict
val no_padding : ctx -> Hir.ty -> verdict

val intrinsic_value : ctx -> string -> Hir.ty -> bool
(** Compile-time value of [@is_zero_valid] / [@is_any_bits_valid]. [Unknown]
    types answer [false]: the intrinsic never claims a validity it cannot prove.
*)

val type_pred_of_ast : ctx -> string -> Va_syntax.Ast.ty -> bool option
(** Comptime-evaluator callback form of the two intrinsics. *)

val type_eq_of_ast : ctx -> Va_syntax.Ast.ty -> Va_syntax.Ast.ty -> bool option
(** Semantic type identity for the compile-time evaluator: aliases expand and
    re-exports name the original declaration. [None] when either side does not
    resolve to a known type. *)

val check_call :
  ctx ->
  Name_res.env ->
  Va_syntax.Ast.expr ->
  Va_syntax.Ast.arg list ->
  Va_base.Span.t ->
  unit
(** Gates on [mem.*] calls: unsafe-only helpers require an unsafe block, zeroing
    helpers reject types that are not zero-valid, and byte reinterpretation
    rejects types that are not any-bits-valid (plus padding for
    [slice_as_bytes]). *)

val check_invalidation_method :
  ctx -> Hir.ty -> string -> Va_base.Span.t -> unit
(** Invalidation methods ([reset]/[deinit] on the allocator owners and
    containers) require an unsafe block asserting unique owning provenance.
    [fs.File.close], [process.Child.kill], and [process.wait] are safe: their
    descriptor and pid fields are private and must-consume checking enforces
    exactly one consuming use. *)

val check_allocator_field : ctx -> Hir.ty -> string -> Va_base.Span.t -> unit
(** Direct vtable field access on [mem.Allocator] ([alloc], [resize], [remap],
    [free]) requires an unsafe block: the raw vtable hands out uninitialized
    memory. *)

val check_instantiation :
  Typeck_state.ctx ->
  (string * Va_syntax.Ast.field list) list ->
  string ->
  Va_syntax.Ast.ty list ->
  Va_base.Span.t ->
  Va_base.Diagnostic.t list
