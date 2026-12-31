open Va_base

(** Untyped AST for VA v0.1 surface syntax (docs/01-06, 08, 13, 14).

    Every node carries a half-open UTF-8 byte [Span.t] (D-DIA-5). The AST is
    purely syntactic: name resolution, bind-versus-assign disambiguation
    (D-VAL-1), union classification (D-TYP-16/D-ERR-7), and conversion versus
    call disambiguation (D-TYP-12) are HIR concerns and are deliberately not
    decided here. [Invalid] nodes appear only in error-recovery output; a
    successful parse never contains them. *)

type ident = { name : string; nspan : Span.t }
(** An identifier occurrence. Paths are [ident list]s, head first. *)

type doc = { dtext : string; dstyle : Token.doc_style; dspan : Span.t }
(** A [///] or [/** ... */] documentation comment (D-SYN-3), attached to the
    following declaration. [dtext] is the raw lexeme. *)

type attribute = {
  aname : ident;
  aargs : expr list;
  anamed : (ident * expr) list;
      (** Named arguments [#[name(key = value)]]; the value is kept as an
          expression, so [using = [close]] carries a list of name expressions
          with their spans. *)
  aspan : Span.t;
}
(** [#[name]] or [#[name(args)]] (Q-SYN-4). Arguments are kept as expressions;
    which attributes exist and what they accept is validated after parsing. *)

and visibility =
  | Private
      (** Unmarked: declarations and methods stay in the defining module; fields
          stay inside the defining package. *)
  | Pub  (** Exported: visible to other packages through the entry. *)

and literal_kind =
  | Lit_int
  | Lit_float
  | Lit_string
  | Lit_raw_string
  | Lit_fenced_string
  | Lit_char
  | Lit_bool

and literal = { lkind : literal_kind; ltext : string; lspan : Span.t }
(** A literal with its exact source lexeme. Value decoding (escapes, radix,
    width checking) is a later pass. *)

and ty = { tdesc : ty_desc; tspan : Span.t }

and ty_desc =
  | Ty_name of ident list  (** [i32], [mem.Allocator], [error.Context]. *)
  | Ty_error  (** The universal [error] type (D-ERR-7). *)
  | Ty_optional of ty  (** [?T] (D-TYP-9). *)
  | Ty_pointer of ty  (** [*T], non-nullable (D-TYP-6). *)
  | Ty_many_pointer of ty  (** [[*]T]. *)
  | Ty_sentinel_pointer of expr option * ty  (** [[*:0]u8] (D-SYS-1). *)
  | Ty_slice of bool * ty  (** [[]T], or [[]const T] when the flag is set. *)
  | Ty_array of expr * ty  (** [[N]T]; [N] is a comptime expression. *)
  | Ty_tuple of ty list  (** [[i32, str]] and return-position [(i32, str)]. *)
  | Ty_record of field list  (** [{ w: f64, h: f64 }] (D-TYP-14). *)
  | Ty_fn of fn_sig  (** [fn(x: i32): i32], [fn[alloc](...)]. *)
  | Ty_union of ty list
      (** [A | B | C]: literal union, [T | null], or error union; the
          classification is semantic (D-TYP-16, D-ERR-7). *)
  | Ty_literal of literal  (** Literal types: ["red"], [42], [true]. *)
  | Ty_null  (** [null] as a union member (D-TYP-9). *)
  | Ty_applied of ident list * ty list
      (** Compiler-parameterised types such as [thread.JoinHandle(i32)]
          (D-CON-2). User-defined generics do not exist in v0 (D-TYP-21); HIR
          rejects applications of non-builtin types. *)
  | Ty_invalid

and field = {
  fname : ident;
  fvis : visibility;
  foptional : bool;  (** [name?: T] sugar for [name: ?T] (D-TYP-15). *)
  fty : ty;
  fattrs : attribute list;
  fdocs : doc list;
  fspan : Span.t;
}

and param = {
  pdesc : param_desc;
  pty : ty option;
  pcomptime : bool;  (** [comptime base: i32] (D-MET-1). *)
  prest : bool;  (** [...values: []i64] rest parameter (D-FUN-5). *)
  pspan : Span.t;
}

and param_desc =
  | Param_name of ident
  | Param_pattern of pattern  (** Destructuring parameter (D-VAL-8). *)
  | Param_variadic  (** Bare [...] on [extern] declarations (D-FUN-5). *)

and fn_sig = {
  extern_linkage : string option;
      (** Linkage of an [extern "c" fn(...)] callback type; [None] for VA fns.
      *)
  params : param list;
  ret : ty option;  (** Colon return type; [None] means inferred. *)
  capture : ident option;  (** Allocator capture [fn[alloc](...)] (D-FUN-2). *)
}

and pattern = { pat_desc : pattern_desc; pat_span : Span.t }

and pattern_desc =
  | Pat_wildcard  (** [_]. *)
  | Pat_name of ident  (** Binding identifier. *)
  | Pat_tuple of pattern list  (** [[a, b]]. *)
  | Pat_record of ident list * (ident * pattern option) list
      (** [Point { x, y }] or [Point { x: px }]. [None] is shorthand. *)
  | Pat_literal of literal  (** Switch literal pattern; sign is in [ltext]. *)
  | Pat_range of expr * expr * bool
      (** [1..=9] / [10..99]; the flag is [true] when inclusive. *)
  | Pat_path of ident list  (** [Color.Red], [FileError.FileNotFound]. *)
  | Pat_type of ty
      (** [case i32] / [case []u8 => |v|]: union member type pattern. *)
  | Pat_invalid

and unop = Neg | Not | Bit_not | Addr | Deref

and binop =
  | Add
  | Sub
  | Mul
  | Div
  | Rem
  | Add_wrap  (** [+%] *)
  | Sub_wrap  (** [-%] *)
  | Mul_wrap  (** [*%] *)
  | Add_sat  (** [+|] *)
  | Sub_sat  (** [-|] *)
  | Mul_sat  (** [*|] *)
  | Shl
  | Shr
  | Bit_and
  | Bit_xor
  | Bit_or
  | Eq
  | Not_eq
  | Lt
  | Le
  | Gt
  | Ge
  | And  (** [&&], short-circuit. *)
  | Is_type  (** [x is T] union member test. *)
  | Or  (** [||], short-circuit or optional fallback (D-TYP-9). *)

and arg = {
  arg_name : ident option;  (** Named argument [radius: 2.0]. *)
  arg_spread : bool;  (** [...values] spread (D-FUN-5). *)
  arg_expr : expr;
  arg_span : Span.t;
}

and expr = { edesc : expr_desc; espan : Span.t }

and expr_desc =
  | Expr_literal of literal
  | Expr_null
  | Expr_name of ident list
      (** Identifier or dotted path. The [error.Context] constructor is the path
          [["error"; "Context"]] (D-ERR-6). *)
  | Expr_dot_shorthand of ident  (** [.linux], [.UnexpectedEof]. *)
  | Expr_unary of unop * expr
  | Expr_binary of binop * expr * expr
  | Expr_range of expr option * expr option * bool
      (** [0..n], [0..=n], [1..]; the flag is [true] when inclusive. *)
  | Expr_call of expr * arg list
      (** Calls and [T(x)] conversions share this node (D-TYP-12). *)
  | Expr_field of expr * ident
  | Expr_tuple_index of expr * string  (** [pair.0]; lexeme of the index. *)
  | Expr_index of expr * expr
  | Expr_slice of expr * expr option * expr option * bool
      (** [items[1..3]], [items[1..]], [items[..3]]; inclusive flag last. *)
  | Expr_propagate of expr  (** Postfix [?] error propagation (D-ERR-3). *)
  | Expr_unwrap_optional of expr  (** [x.?] assert-present (D-TYP-9). *)
  | Expr_list of expr list
  | Expr_vec of ty * expr list
      (** [[1, 2, 3]] array literal or [[7, "a"]] tuple literal; the expected
          type decides (D-TYP-10). *)
  | Expr_record of ident list option * (ident * expr) list
      (** [{ x: 1, y: 2 }] or [Point { x: 1, y: 2 }]. Shorthand [{ x }] is
          stored as the field bound to the same-named expression. *)
  | Expr_block of block
  | Expr_if of if_expr
  | Expr_switch of expr * arm list
  | Expr_while of ident option * expr * ident option * block
      (** Optional [:label], condition, optional [|capture|], body. A [while] is
          an expression via [break value] (D-CTL-3). *)
  | Expr_closure of fn_sig * block
  | Expr_intrinsic of ident * expr list
      (** [@import("mem")], [@size_of(u32)]. Type arguments are [Expr_type]
          nodes; interpretation is by intrinsic name. *)
  | Expr_type of ty  (** A type in expression position, e.g. [[]u8(buf)]. *)
  | Expr_unsafe of block  (** [unsafe { ... }] (D-SYS-8). *)
  | Expr_comptime of block  (** [comptime { ... }] (D-MET-1). *)
  | Expr_asm of literal * (expr * ident) list
      (** [asm("nop")] / [asm("...", [x, y] : outputs, "memory" : clobbers)]
          (D-SYS-2). *)
  | Expr_unreachable  (** [unreachable], type [never] (D-CTL-8). *)
  | Expr_invalid

and if_expr = {
  if_comptime : bool;  (** [comptime if] (D-MET-3). *)
  if_cond : expr;
  if_capture : ident option;  (** [if (maybe) |value|] (D-TYP-9). *)
  if_then : block;
  if_else : else_branch option;
}

and else_branch = Else_block of block | Else_if of expr

and arm = {
  arm_pat : pattern option;  (** [None] is the [else] catch-all arm. *)
  arm_guard : expr option;  (** [case n if n > 0] (D-CTL-2). *)
  arm_payload : ident list;  (** [case Shape.Rect => |w, h|] (D-CTL-2). *)
  arm_body : block;
  arm_span : Span.t;
}

and block = { bstmts : stmt list; bspan : Span.t }
(** A braced block. The final [Stmt_expr], when present, is the block value
    (Q-SYN-2); that distinction is semantic. *)

and stmt = { sdesc : stmt_desc; sspan : Span.t; sdocs : doc list }

and stmt_desc =
  | Stmt_decl of item  (** A declaration in statement position. *)
  | Stmt_expr of expr
  | Stmt_assign of assign_target * assign_op * expr
      (** Assignment is a statement, not an expression. A bare [name = expr]
          only reassigns an existing mutable binding; declarations require
          [const], [comptime const], or [var]. *)
  | Stmt_return of expr option
  | Stmt_break of ident option * expr option  (** [break], [break :outer v]. *)
  | Stmt_continue of ident option
  | Stmt_defer of expr
  | Stmt_errdefer of expr
  | Stmt_for of ident option * pattern * expr * block
      (** Optional [:label], loop pattern, iterable, body (D-CTL-4). *)
  | Stmt_invalid

and assign_target =
  | Target_expr of expr  (** Name, field, index, or dereference place. *)
  | Target_pattern of pattern  (** [[a, b] = pair], [Point { x, y } = p]. *)

and assign_op =
  | Assign
  | Assign_add
  | Assign_sub
  | Assign_mul
  | Assign_div
  | Assign_rem
  | Assign_bit_and
  | Assign_bit_or
  | Assign_bit_xor
  | Assign_shl
  | Assign_shr
  | Assign_add_sat
  | Assign_sub_sat
  | Assign_mul_sat

and binding_kind =
  | Bind_const  (** [const name = expr], runtime immutable (D-SYN-5). *)
  | Bind_comptime_const  (** [comptime const name = expr] (D-VAL-2). *)
  | Bind_var
      (** [var name = expr], mutable; initializer may be omitted when annotated,
          zero-initialised (D-VAL-5). *)

and binding = {
  bkind : binding_kind;
  bpattern : pattern;
  bty : ty option;
  binit : expr option;
  bvis : visibility;
}

and variant = {
  vname : ident;
  vpayload : field list;  (** Named payload fields [Circle(radius: f64)]. *)
  vdiscriminant : expr option;  (** [Red = 0]. *)
  vattrs : attribute list;
  vdocs : doc list;
  vspan : Span.t;
}

and item = {
  idesc : item_desc;
  ispan : Span.t;
  iattrs : attribute list;
  idocs : doc list;
}

and item_desc =
  | Item_fn of {
      fname : ident;
      fowner : ty option;
      fowner_binders : ident list;
      fowner_value_binders : (ident * ty) list;
      funsafe : bool;
      fvis : visibility;
      fsig : fn_sig;
      fextern : string option;
          (** Linkage string of [extern "c" fn ...]; [None] for VA fns. *)
      fbody : block option;  (** [None] only for [extern] declarations. *)
    }
  | Item_struct of { sname : ident; svis : visibility; sfields : field list }
  | Item_enum of {
      ename : ident;
      evis : visibility;
      ebacking : ty option;  (** [enum Color : u8] backing type. *)
      eerror : bool;  (** [enum(error)] error enum (D-ERR-8). *)
      evariants : variant list;
    }
  | Item_type_alias of { tname : ident; tvis : visibility; tty : ty }
  | Item_binding of binding
  | Item_test of {
      test_name : literal;
      test_bench : bool;
      test_vis : visibility;
      test_body : block;
    }  (** [test "name" { ... }] / [bench "name" { ... }] (D-TOO-3). *)
  | Item_comptime of visibility * expr
      (** [comptime if ... { ... }] conditional compilation at item level
          (D-MET-3); the expression is an [Expr_if] with [if_comptime]. *)
  | Item_invalid

type file = { fitems : item list; fspan : Span.t }

let owner_base_name = function
  | None -> None
  | Some { tdesc = Ty_name path | Ty_applied (path, _); _ } -> (
      match List.rev path with last :: _ -> Some last.name | [] -> None)
  | Some _ -> None

(* Method owner head: [List(T: type).push] stores the owner type
   [List(T)] in [fowner] and [T] in [fowner_binders]. A bare head
   argument is a concrete type (a specialization); only an explicit
   [name: type] argument binds, at any nesting depth. *)

let binder_names binders = List.map (fun (id : ident) -> id.name) binders

let is_binder_ty binders (ty : ty) =
  match ty.tdesc with
  | Ty_name [ id ] -> List.mem id.name (binder_names binders)
  | _ -> false

(* Structural encoding of a head pattern for backing symbols. Binder
   positions encode as [any] whatever their name, so renamed binders
   are the same method and a specialization is a different symbol
   from the generic definition it specializes. *)
let rec encode_head_ty binders (ty : ty) : string =
  match ty.tdesc with
  | Ty_name [ id ] when List.mem id.name (binder_names binders) -> "any"
  | Ty_name path -> String.concat "_" (List.map (fun id -> id.name) path)
  | Ty_applied (path, args) ->
      String.concat "_" (List.map (fun id -> id.name) path)
      ^ "("
      ^ String.concat "," (List.map (encode_head_ty binders) args)
      ^ ")"
  | Ty_pointer t -> "ptr(" ^ encode_head_ty binders t ^ ")"
  | Ty_optional t -> "opt(" ^ encode_head_ty binders t ^ ")"
  | Ty_many_pointer t -> "manyptr(" ^ encode_head_ty binders t ^ ")"
  | Ty_sentinel_pointer (_, t) -> "sentptr(" ^ encode_head_ty binders t ^ ")"
  | Ty_slice (is_const, t) ->
      (if is_const then "cslice(" else "slice(")
      ^ encode_head_ty binders t ^ ")"
  | Ty_array (_, t) -> "array(" ^ encode_head_ty binders t ^ ")"
  | Ty_tuple ts ->
      "tuple(" ^ String.concat "," (List.map (encode_head_ty binders) ts) ^ ")"
  | Ty_union ts ->
      "union(" ^ String.concat "," (List.map (encode_head_ty binders) ts) ^ ")"
  | Ty_record fields ->
      "record("
      ^ String.concat ","
          (List.map
             (fun (f : field) ->
               f.fname.name ^ ":" ^ encode_head_ty binders f.fty)
             fields)
      ^ ")"
  | Ty_fn _ -> "fn"
  | Ty_literal lit -> "lit(" ^ lit.ltext ^ ")"
  | Ty_error -> "error"
  | Ty_null -> "null"
  | Ty_invalid -> "invalid"

let sanitize_symbol s =
  String.map
    (fun c ->
      if
        (c >= 'a' && c <= 'z')
        || (c >= 'A' && c <= 'Z')
        || (c >= '0' && c <= '9')
        || c = '_'
      then c
      else '_')
    s

(* True when every top-level head argument is a binder: the fully
   generic definition, whose symbol keeps the plain [Owner$method]
   form. Any concrete or nested argument is a specialization pattern
   and carries its encoding in the symbol. *)
let head_is_generic binders = function
  | Some { tdesc = Ty_applied (_, args); _ } ->
      args <> [] && List.for_all (is_binder_ty binders) args
  | _ -> false

(* Compiler-owned backing symbol for an owner-qualified method. The
   [$] makes it unspellable in source; identity is refined by the
   receiver/owner type at resolution, never by this spelling alone.
   A specialization symbol is [Owner$<pattern>$method], so the
   [$method] suffix still selects candidates by method name. *)
let fn_symbol_name fowner binders fname =
  match (owner_base_name fowner, fowner) with
  | Some owner, Some { tdesc = Ty_applied (_, args); _ }
    when not (head_is_generic binders fowner) ->
      let pattern =
        String.concat "_" (List.map (encode_head_ty binders) args)
      in
      let hash = String.sub (Digest.to_hex (Digest.string pattern)) 0 8 in
      owner ^ "$" ^ sanitize_symbol pattern ^ "_h" ^ hash ^ "$" ^ fname.name
  | Some owner, _ -> owner ^ "$" ^ fname.name
  | None, _ -> fname.name

(* Display form of an owner head as written, binders included:
   [Pair(Box(T: type), i32)]. *)
let rec ty_display binders (ty : ty) : string =
  match ty.tdesc with
  | Ty_name [ id ] when List.mem id.name (binder_names binders) ->
      id.name ^ ": type"
  | Ty_name path -> String.concat "." (List.map (fun id -> id.name) path)
  | Ty_applied (path, args) ->
      String.concat "." (List.map (fun id -> id.name) path)
      ^ "("
      ^ String.concat ", " (List.map (ty_display binders) args)
      ^ ")"
  | Ty_pointer t -> "*" ^ ty_display binders t
  | Ty_optional t -> "?" ^ ty_display binders t
  | Ty_many_pointer t -> "[*]" ^ ty_display binders t
  | Ty_sentinel_pointer (_, t) -> "[*:0]" ^ ty_display binders t
  | Ty_slice (is_const, t) ->
      (if is_const then "[]const " else "[]") ^ ty_display binders t
  | Ty_array (_, t) -> "[_] " ^ ty_display binders t
  | Ty_tuple ts ->
      "[" ^ String.concat ", " (List.map (ty_display binders) ts) ^ "]"
  | Ty_union ts -> String.concat " | " (List.map (ty_display binders) ts)
  | Ty_record fields ->
      "{ "
      ^ String.concat ", "
          (List.map
             (fun (f : field) -> f.fname.name ^ ": " ^ ty_display binders f.fty)
             fields)
      ^ " }"
  | Ty_fn _ -> "fn(...)"
  | Ty_literal lit -> lit.ltext
  | Ty_error -> "error"
  | Ty_null -> "null"
  | Ty_invalid -> "_"
