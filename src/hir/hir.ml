open Va_base

(** Typed HIR for VA v0.1 (roadmap Phase 2).

    Produced from the untyped AST after Level-2 [builtin] pruning (D-STD-10),
    name resolution, and typechecking. Every expression carries its resolved
    [ty] and span (D-DIA-5). Names are resolved to dotted paths;
    bind-versus-assign (D-VAL-1), union classification (D-TYP-16/D-ERR-7), and
    conversion-versus-call (D-TYP-12) are decided here. [Invalid] nodes appear
    only when diagnostics were also reported; a successful lowering never
    contains them. *)

type int_width = I8 | I16 | I32 | I64 | Isize | U8 | U16 | U32 | U64 | Usize

type ty =
  | Ty_void
  | Ty_never
  | Ty_bool
  | Ty_int of int_width
  | Ty_float of int
  | Ty_char
  | Ty_str
  | Ty_named of string list
  | Ty_optional of ty
  | Ty_pointer of ty
  | Ty_many_pointer of ty
  | Ty_sentinel_pointer of string option * ty
  | Ty_slice of ty * bool
  | Ty_array of int option * ty
  | Ty_vec of ty * int
  | Ty_tuple of ty list
  | Ty_range of ty
  | Ty_record of (string * ty * bool) list
  | Ty_fn of fn_ty
  | Ty_union of ty list
  | Ty_error_union of ty * string list list
  | Ty_error
  | Ty_join_handle of ty
  | Ty_literal of string
  | Ty_null
  | Ty_module of string
  | Ty_type
  | Ty_invalid

and fn_ty = {
  params : (string option * ty * bool) list;
  ret : ty;
  variadic : bool;
  comptime_params : string list;
}

type literal_kind =
  | Lit_int
  | Lit_float
  | Lit_string
  | Lit_raw_string
  | Lit_fenced_string
  | Lit_char
  | Lit_bool

type arg = {
  aname : string option;
  aspread : bool;
  aexpr : expr;
  aspan : Span.t;
}

and call_kind =
  | Call_normal
  | Call_extern
  | Call_conversion
  | Call_method
  | Call_fmt

and expr = { ety : ty; edesc : expr_desc; espan : Span.t }

and expr_desc =
  | Expr_literal of literal_kind * string
  | Expr_null
  | Expr_name of string list
  | Expr_dot_shorthand of string
  | Expr_unary of Va_syntax.Ast.unop * expr
  | Expr_binary of Va_syntax.Ast.binop * expr * expr
  | Expr_range of expr option * expr option * bool
  | Expr_call of call_kind * expr * arg list
  | Expr_field of expr * string
  | Expr_tuple_index of expr * int
  | Expr_index of expr * expr
  | Expr_slice of expr * expr option * expr option * bool
  | Expr_propagate of expr
  | Expr_unwrap_optional of expr
  | Expr_list of expr list
  | Expr_record of string list option * (string * expr) list
  | Expr_block of block
  | Expr_if of expr * string option * block * else_branch option * bool
    (* The bool marks a compile-time-pruned conditional: only the
         taken side was typechecked and the other side is empty.
         Across instantiations and targets both sides are possible,
         so code after it is not unreachable. *)
  | Expr_switch of expr * arm list
  | Expr_while of string option * expr * string option * block
  | Expr_closure of
      fn_ty * (string * ty * bool) list * (string * ty) list * block
  | Expr_intrinsic of string * ty option * string option * expr list
  | Expr_type of ty
  | Expr_unsafe of block
  | Expr_comptime of block
  | Expr_asm of string * (expr * string) list
  | Expr_unreachable
  | Expr_invalid

and else_branch = Else_block of block | Else_if of expr

and arm = {
  apat : pattern option;
  aguard : expr option;
  apayload : (string * string * ty) list;
  abody : block;
  aspan : Span.t;
}

and pattern = { pty : ty; pdesc : pattern_desc; pspan : Span.t }

and pattern_desc =
  | Pat_wildcard
  | Pat_name of string
  | Pat_tuple of pattern list
  | Pat_record of string list * (string * pattern) list
  | Pat_literal of literal_kind * string
  | Pat_range of expr * expr * bool
  | Pat_path of string list
  | Pat_type of ty
  | Pat_invalid

and block = { bstmts : stmt list; bty : ty; bspan : Span.t }
and stmt = { sdesc : stmt_desc; sspan : Span.t }

and stmt_desc =
  | Stmt_decl of item
  | Stmt_expr of expr
  | Stmt_assign of assign_target * Va_syntax.Ast.assign_op * expr
  | Stmt_return of expr option
  | Stmt_break of string option * expr option
  | Stmt_continue of string option
  | Stmt_defer of expr
  | Stmt_errdefer of expr
  | Stmt_for of string option * pattern * expr * block
  | Stmt_invalid

and assign_target = Target_expr of expr | Target_pattern of pattern
and binding_kind = Bind_const | Bind_comptime_const | Bind_var
and visibility = Private | Pub

and param = {
  pname : string option;
  ppattern : pattern option;
  pty : ty;
  prest : bool;
  pcomptime : bool;
  pcallback : bool;
  pspan : Span.t;
}

and field = {
  fname : string;
  fvis : visibility;
  fty : ty;
  foptional : bool;
  fspan : Span.t;
}

and variant = {
  vname : string;
  vpayload : field list;
  vdiscriminant : expr option;
  vspan : Span.t;
}

and layout = { lpacked : bool; lalign : int option; lc : bool }
(** Struct layout attributes: #[packed], #[align(N)], #[c] (D-TYP-4). *)

and item = { idesc : item_desc; ispan : Span.t }

and item_desc =
  | Item_fn of {
      fname : string;
      fvis : visibility;
      fparams : param list;
      fret : ty;
      fvariadic : bool;
      fextern : string option;
      funsafe : bool;
      flink_libs : string list;
      finline : string option;
      fcold : bool;
      fdeprecated : string option;
      fguard : (int * ty) option;
      fbody : block option;
    }
  | Item_struct of {
      sname : string;
      svis : visibility;
      sfields : field list;
      slayout : layout;
      ssynchronized : bool;
    }
  | Item_enum of {
      ename : string;
      evis : visibility;
      ebacking : ty option;
      eerror : bool;
      evariants : variant list;
    }
  | Item_type_alias of { tname : string; tvis : visibility; tty : ty }
  | Item_binding of {
      bkind : binding_kind;
      bpattern : pattern;
      bty : ty;
      binit : expr option;
      bvis : visibility;
    }
  | Item_test of { test_name : string; test_bench : bool; test_body : block }
  | Item_pruned
  | Item_invalid

(* Compile-time value of an exported const, carried properly through
   [member] so importers never re-derive it from encoded names. *)
type const_value =
  | CInt of int64
  | CFloat of float
  | CBool of bool
  | CStr of string
  | CArray of const_value list
  | CVec of string option * const_value list
  | CRecord of string option * (string * const_value) list

(* What an exported name is. Bindings carry their kind, initializer, and
   evaluated const value (when compile-time known); nominal types carry
   their declaration so identity/layout never travel through side lists. *)
type template_env = {
  tenv_members : string list;
  tenv_imports : (string * string) list;
}
(** Defining-module environment of a type-function template: member names its
    body may reference bare, and its import aliases mapped to canonical module
    identities, so instantiation in an importer can qualify references back to
    the defining module. *)

type member_kind =
  | Member_fn
  | Member_template of Va_syntax.Ast.item * template_env
  | Member_binding of {
      bkind : binding_kind;
      binit : expr option;
      bconst : (const_value * string option) option;
      breexport : string option;
    }
  | Member_struct of field list * layout * bool
  | Member_enum of bool * variant list
  | Member_alias
  | Member_reexport of { target_module : string; target_name : string }
      (** Single-item re-export: an additional name for the original declaration
          in [target_module]. Identity, kind, and symbol all stay with the
          original; this member creates no new declaration. [target_module] is
          the defining module's canonical identity (path, or stdlib package
          name). *)

type must_consume_decl = {
  mc_path : string list;
      (** Defining-module identity plus type name, e.g. [["fs"; "File"]]. *)
  mc_finishers : string list;
      (** Methods listed in [using = [...]], in declaration order. *)
  mc_finisher_sigs : string list;
      (** Display signature per finisher, parallel to [mc_finishers], for
          forgotten-value diagnostics. Never a fabricated call. *)
  mc_self_indices : int list;
      (** Receiver parameter index per finisher, parallel to [mc_finishers]: the
          backdrop-first shape puts [self] second. *)
  mc_borrowers : (string * int) list;
      (** Defining-module receiver functions not listed as finishers,
          with receiver index: unlisted methods and backdrop-first
          free functions taking [self]. They borrow (trusted). *)
}
(** A validated #[must_consume(using = [...])] declaration. Carried as module
    metadata and on the exported member so importers and MIR flow checking
    enforce the same obligation. *)

type member = {
  mem_name : string;
  mem_ty : ty;
  mem_vis : visibility;
  mem_kind : member_kind;
  mem_unsafe : bool;
  mem_guard : (int * ty) option;
      (** #[narrows(param, Type)]: parameter index and narrowed type. *)
  mem_must_consume : must_consume_decl option;
      (** Set on the struct, enum, or type-function member that declared
          #[must_consume], so importers inherit the obligation. *)
}

type module_ = {
  mname : string;
  mitems : item list;
  mexports : member list;
  mwarnings : Va_base.Diagnostic.t list;
  mmust_consume : must_consume_decl list;
  (* Canonical paths of #[synchronized] types visible to this
     module (its own plus imported), validated in the defining
     stdlib module. Carried so MIR escape checking, which runs
     before imported declarations are merged in, admits move
     capture of synchronized handles. *)
  msynchronized : string list list;
}

(* The closed [builtin] enum surface. Variant order is the runtime
   tag order. One canonical list for typechecking, MIR lowering, and
   codegen so the three cannot drift. *)
let builtin_variant_names = function
  | [ "builtin"; "Os" ] ->
      Some [ "linux"; "macos"; "windows"; "freebsd"; "wasi"; "freestanding" ]
  | [ "builtin"; "Arch" ] ->
      Some [ "x86_64"; "aarch64"; "riscv64"; "x86"; "arm"; "wasm32" ]
  | [ "builtin"; "Abi" ] -> Some [ "gnu"; "musl"; "msvc"; "none" ]
  | [ "builtin"; "Endian" ] -> Some [ "little"; "big" ]
  | [ "builtin"; "Optimize" ] ->
      Some [ "debug"; "release_safe"; "release_fast"; "release_small" ]
  | _ -> None
