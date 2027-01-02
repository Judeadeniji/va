open Va_base
open Va_hir

(** UB-free SSA MIR (D-CMP-2, roadmap Phase 3).

    Strict SSA: explicit basic blocks with block parameters (no phis), typed
    temporaries defined once, explicit load/store through lexical slots,
    explicit defer/unwind edges ([iunwind] on potentially panicking
    instructions, D-ERR-13), and explicit trap operations for checked
    arithmetic, bounds, null unwrap, and [unreachable] (D-CTL-8) so MIR-to-LLVM
    lowering never needs LLVM UB flags (D-CMP-3). Every value, instruction,
    slot, and terminator carries a source span (D-DIA-5) for flow/escape
    diagnostics with exact spans.

    Types are reused from typed HIR; representation choices (error-union tag
    layout D-ERR-12, slice ptr+len, optional layout) belong to Phase 4 codegen,
    not MIR. *)

type ty = Hir.ty

(** Provenance for D-MEM-14 escape analysis. [Prov_frame] is a reference into a
    lexical frame slot (address-of, or a slice/view derived from one);
    [Prov_backdrop_stack] is a stack-linked backdrop node (D-CON-15);
    [Prov_static] never dangles (static root, globals). *)
type provenance =
  | Prov_unknown
  | Prov_frame of string * int
  | Prov_backdrop_stack of int
  | Prov_static

type value = {
  vid : int;
  vname : string;
  vty : ty;
  vspan : Span.t;
  vprov : provenance;
}

type slot = {
  sid : int;
  sname : string;
  sty : ty;
  sspan : Span.t;
  sdepth : int;
}
(** Lexical binding storage. [sdepth] is the lexical block depth that owns the
    slot; storing a frame reference into a shallower slot is an escape
    (D-MEM-14). *)

type trap_kind =
  | Trap_overflow
  | Trap_div_by_zero
  | Trap_shift
  | Trap_bounds
  | Trap_null_unwrap
  | Trap_unreachable
  | Trap_panic

type call_kind = Call_direct | Call_indirect | Call_method | Call_extern

type aggregate_kind =
  | Agg_tuple
  | Agg_array
  | Agg_record of string list option * string list
  | Agg_variant of string list

(* A defer or errdefer registration or cleanup boundary for a
   binding captured by reference (a pointer-receiver finisher or
   an allocator owner), where no snapshot store marks the
   obligation as scheduled. Flow checking only; no code. *)
type defer_mark = Defer_register | Errdefer_register | Defer_cleanup

type instr_desc =
  | Const of Hir.literal_kind * string
  | Null
  | Zero of ty
  | Alloca of slot
  | Load of slot
  | Store of slot * value
  | Load_ptr of value
  | Store_ptr of value * value
  | Addr_of of slot
  | Field_addr of value * string
  | Index_addr of value * value
  | Binary of Va_syntax.Ast.binop * value * value * bool
      (** [checked] traps on overflow/div-by-zero/shift (D-SAF-1/2). *)
  | Unary of Va_syntax.Ast.unop * value
  | Call of value * value list * call_kind
  | Intrinsic of string * ty option * string option * value list
  | Convert of value * ty
  | Aggregate of aggregate_kind * value list
  | Extract of value * string
  | Make_optional of value option
  | Make_error_union of value * bool
      (** Payload and [is_error] tag (D-ERR-7 tagged union). *)
  | Is_error of value
  | Unwrap_error of value
  | Unwrap_optional of value
      (** Traps [Trap_null_unwrap] when absent (D-SAF-5). *)
  | Is_null of value
  | Make_slice of value * value * value
      (** Base, start, length; bounds already checked. *)
  | Slice_len of value
  | Bounds_check of value * value
      (** Index, length; traps [Trap_bounds] (D-SAF-1). *)
  | Utf8_boundary_check of value * value * value
      (** Str base, index, length; traps mid-character slice bounds. *)
  | Make_range of value * value * bool
      (** Lo, hi, inclusive. Proper MIR range value; HIR type is the Phase 2
          tuple-shaped placeholder, representation is Phase 4. *)
  | Closure of string * value list
      (** Lifted function name and capture values. *)
  | Asm of string * (value * string) list * string list
  | Global_ref of string list
  | Fn_ref of string list
  | Fn_value of string list
  | Discriminant of value * string list
  | Defer_mark of slot * defer_mark
      (** Enum/error variant test for switch dispatch; result is bool. Tag
          numbering is Phase 4 layout (D-ERR-12). *)

type instr = {
  iresult : value option;
  idesc : instr_desc;
  ispan : Span.t;
  iunwind : int option;
      (** Panic cleanup block (defer chain ending in [Resume_panic]) entered if
          this instruction panics (D-ERR-13). *)
}

type terminator = { tdesc : terminator_desc; tspan : Span.t }

and terminator_desc =
  | Jump of int * value list
  | Branch of value * int * value list * int * value list * bool
  | Switch of value * (string * int) list * int
      (** Scrutinee, (case key, block) list, default block. *)
  | Return of value option
  | Trap of trap_kind
  | Resume_panic

type block = {
  bid : int;
  bname : string;
  bparams : value list;
  binstrs : instr list;
  bterm : terminator;
}

type fn = {
  fname : string;
  fparams : value list;
  fret : ty;
  fslots : slot list;
  fblocks : block list;
  fspan : Span.t;
  ftest : bool;
  fextern : string option;
  fhas_body : bool;
  fvariadic : bool;
  finline : string option;
  fcold : bool;
  fscope : bool;
  fcomptime : int list;
}

(** Type declarations carried for Phase 4 layout (struct/enum fields, variant
    order for opaque tags D-ERR-12, alias targets). *)
type type_decl =
  | Decl_struct of string * Hir.field list * Hir.layout * bool
  | Decl_enum of string * ty option * bool * Hir.variant list
  | Decl_alias of string * ty

type global = { gname : string; gty : ty; gspan : Span.t }

type module_ = {
  mname : string;
      (** Defining module name ([backdrop] for the standard library package that
          defines the view type, empty after merging). *)
  mfns : fn list;
  mglobals : global list;
  mdecls : type_decl list;
  mlink_libs : string list;
  mmust_consume : Hir.must_consume_decl list;
  msynchronized : string list list;
}

val normalize_stdlib_path : string list -> string list
val is_sync_handle_ty : ty -> bool

val identity_in_package : string -> string -> bool
(** [identity_in_package package identity] is true when [identity] is the
    canonical defining-module identity of a module in the standard library
    [package]: the package name itself for its entry module, a package-relative
    path for an implementation module, either form under the internal NUL
    prefix, or the mangled [.package.hash] segment form. *)

val is_package_ty : string -> string -> ty -> bool
(** [is_package_ty package name ty] is true when [ty] is the named type [name]
    defined by a module of the standard library [package], however it was
    reached (direct import, re-export, or alias). *)

val is_allocator_owner_ty : ty -> bool
(** [mem.heap.Gpa], [mem.heap.Fixed], [mem.heap.Arena],
    [mem.heap.DebugAllocator], and [testing.FailingAllocator]: move-only
    allocator owners that must be finished with [deinit] exactly once or
    transferred. *)

val is_must_consume_ty : ty -> bool
(** [thread.JoinHandle(T)] and [backdrop.CancelSource] (D-CTL-9, D-MEM-9): the
    v0.1 non-copyable, must-consume types. *)

val decl_key : string list -> string
val decl_fields : type_decl list -> string list -> ty list option
val decl_fields_reexport : type_decl list -> string list -> ty list option
val is_must_consume_ty_in : type_decl list -> ty -> bool

val is_resource_handle_ty : ty -> bool
(** [fs.File], [fs.FileReader], [fs.FileWriter], and [process.Child]: handles
    that finish an operating system object exactly once and may not cross
    threads or be retained in untracked storage. *)

val contains_resource_handle_ty_in : type_decl list -> ty -> bool
val contains_allocator_owner_ty_in : type_decl list -> ty -> bool
val contains_non_owner_must_consume_ty_in : type_decl list -> ty -> bool

val contains_retained_handle_form_in : type_decl list -> ty -> bool
(** True when the type contains an optional or error-union node wrapping a
    resource handle, at any depth through aggregates and named declarations. *)

val has_fn_ty_in : type_decl list -> ty -> bool
val has_ref_ty_in : type_decl list -> ty -> bool
val has_mut_ref_ty_in : type_decl list -> string list list -> ty -> bool
val is_synchronized_ty_in : type_decl list -> string list list -> ty -> bool
val is_move_crossable_ty_in : type_decl list -> string list list -> ty -> bool
val is_backdrop_ty : ty -> bool

val closure_capture_tys : fn -> value -> ty list option
(** Capture types of a function value when every value reaching it in the
    function is a closure literal or named function with the same capture
    layout; [None] when the captures are not visible there. Spawn failure
    cleanup is generated from this layout. *)

val trap_kind_to_string : trap_kind -> string
val provenance_to_string : provenance -> string
val successors : terminator_desc -> int list
