open Va_base

type decls = {
  structs : (string * Hir.field list * Hir.visibility) list;
  enums : (string * bool * Hir.variant list * Hir.visibility) list;
  aliases : (string * Va_syntax.Ast.ty) list;
}

type local_reexport = {
  lr_name : string;
  lr_module : string;
  lr_target : string;
  lr_member : Hir.member;
}
(** A single-item re-export declared in this module: bare uses of [lr_name]
    resolve to the original declaration. *)

type narrowing_fact =
  string
  * Hir.ty option
  * Hir.ty option
  * Va_base.Span.t
  * string list
  * string list
(** (place, then-type, else-type, binding span, then-excluded variants,
    else-excluded variants); [None] type means that side does not narrow.
    Excluded variants are enum (or bool) cases flow has ruled out on that side,
    so switch exhaustiveness can skip them. *)

type ctx = {
  target : Target.t;
  builtin_aliases : string list;
  diags : Diagnostic.t list ref;
  decls : decls;
  unsafe_depth : int;
  thread_scope_depth : int;
  callback_place : bool;
  current_item : string;
  callback_params : string list;
  ret_ty : Hir.ty option;
  returns : (Hir.ty * Va_base.Span.t) list ref;
  in_defer : bool;
  in_comptime : bool;
  loops : (string option * Hir.ty option ref) list;
  narrowing : (string * Hir.ty * bool ref * Va_base.Span.t) list;
  excluded_variants : (string * string * bool ref * Va_base.Span.t) list;
  aliases : (string * string * Va_base.Span.t * Va_base.Span.t) list ref;
  user_modules : (string * Hir.member list) list;
  module_ids : (string * string) list;
  same_package_modules : string list;
  comptime_consts : (string * Typeck_comptime.value) list;
  comptime_fns : Typeck_comptime.fn_decl list;
  comptime_params : (string * string list) list;
  inferred_rets : (string * Hir.ty) list;
  imported_structs : (string * Hir.field list) list;
  imported_enums : (string * bool * Hir.variant list * Hir.visibility) list;
  imported_aliases : (string * Hir.ty * Hir.visibility) list;
  import_aliases : (string * string) list;
  in_fn_body : bool;
  current_comptime_params : string list;
  include_tests : bool;
  deprecated : (string * string) list;
  allowed_warnings : string list;
  direct_builtin_call : bool;
  receiver_addr_span : Va_base.Span.t option;
  receiver_deref_span : Va_base.Span.t option;
  local_methods : (string * bool * Va_syntax.Ast.visibility) list;
  local_comptime : string list;
  struct_layouts : (string * Hir.layout) list;
  comptime_failed : string list;
  const_widths : (string * string) list;
  module_name : string;
  synchronized_types : string list list;
  must_consume_decls : Hir.must_consume_decl list;
  local_reexports : local_reexport list;
  namespace_aliases : (string * string) list;
      (** Local [const heap = mem.heap] bindings: name to the canonical module
          identity the namespace re-export names, so a type written [heap.Gpa]
          is the defining module's type. *)
  guards : (string * int * Hir.ty) list;
      (** User type guards declared in this module: function name, parameter
          index, narrowed type. #[narrows(param, Type)] *)
  guard_aliases :
    (string * Va_base.Span.t * narrowing_fact list * bool ref) list;
      (** [const ok = <check>] bindings: testing [ok] narrows like testing the
          check itself, until the checked place changes. *)
}

type checker = {
  expr :
    ctx ->
    Name_res.env ->
    expected:Hir.ty option ->
    Va_syntax.Ast.expr ->
    Hir.expr;
  block :
    ctx ->
    Name_res.env ->
    expected:Hir.ty option ->
    Va_syntax.Ast.block ->
    Hir.block;
  stmt :
    ctx -> Name_res.env -> Va_syntax.Ast.stmt -> Name_res.env * Hir.stmt list;
  pattern :
    ctx ->
    Name_res.env ->
    Hir.ty ->
    bool ->
    Va_syntax.Ast.pattern ->
    Name_res.env * Hir.pattern;
  item : ctx -> Name_res.env -> Va_syntax.Ast.item -> Hir.item;
}

let make_ctx ~target ~builtin_aliases ?(user_modules = []) decls =
  {
    target;
    builtin_aliases;
    diags = ref [];
    decls;
    unsafe_depth = 0;
    thread_scope_depth = 0;
    callback_place = false;
    current_item = "";
    callback_params = [];
    ret_ty = None;
    returns = ref [];
    in_defer = false;
    in_comptime = false;
    loops = [];
    narrowing = [];
    excluded_variants = [];
    aliases = ref [];
    user_modules;
    module_ids = [];
    same_package_modules = [];
    comptime_consts = [];
    comptime_fns = [];
    comptime_params = [];
    inferred_rets = [];
    imported_structs = [];
    imported_enums = [];
    imported_aliases = [];
    import_aliases = [];
    in_fn_body = false;
    current_comptime_params = [];
    include_tests = false;
    deprecated = [];
    allowed_warnings = [];
    direct_builtin_call = false;
    receiver_addr_span = None;
    receiver_deref_span = None;
    local_methods = [];
    local_comptime = [];
    struct_layouts = [];
    comptime_failed = [];
    const_widths = [];
    module_name = "";
    synchronized_types = [];
    must_consume_decls = [];
    local_reexports = [];
    namespace_aliases = [];
    guards = [];
    guard_aliases = [];
  }

let error ctx code span message =
  ctx.diags := Diagnostic.error ~code ~span message :: !(ctx.diags)

(* A rest parameter collects every trailing argument, so nothing may
   follow it: a parameter after it could never be filled distinctly
   and lowering would hand the callee shifted values. The bare
   extern variadic is likewise final. *)
let validate_rest_params ctx (params : Va_syntax.Ast.param list) =
  let module Ast = Va_syntax.Ast in
  (* The same signature can be resolved more than once (an alias and
     each use); report each distinct problem once. *)
  let error ctx code span message =
    if
      not
        (List.exists
           (fun (d : Diagnostic.t) ->
             d.code = code && d.span = span && d.message = message)
           !(ctx.diags))
    then error ctx code span message
  in
  let rest_count =
    List.length (List.filter (fun (p : Ast.param) -> p.prest) params)
  in
  let rec go seen_rest = function
    | [] -> ()
    | (p : Ast.param) :: rest ->
        (match p.pdesc with
        | Ast.Param_variadic ->
            if rest <> [] then
              error ctx "E0302" p.pspan
                "bare `...` must be the last parameter. Move it after every \
                 named parameter"
        | Ast.Param_name id when p.prest ->
            if seen_rest then
              error ctx "E0302" p.pspan
                "at most one rest parameter is allowed. Combine the trailing \
                 values into one `...name: T` parameter"
            else if rest <> [] && rest_count = 1 then
              error ctx "E0302" p.pspan
                ("rest parameter `..." ^ id.name
               ^ "` must be the last parameter, because it collects every \
                  trailing argument. Move it after the parameters that follow \
                  it, or take a slice parameter instead")
        | Ast.Param_name _ | Ast.Param_pattern _ -> ());
        go (seen_rest || p.prest) rest
  in
  go false params

let warn ctx ?fix code span message =
  ctx.diags := Diagnostic.warning ~code ~span ?fix message :: !(ctx.diags)

(* Enforced lint: error severity, but carried in the warning channel
   so #[allow] and -Wno-<family> still suppress it before the driver
   fails the build. [has_errors] therefore ignores W codes. *)
let lint_error ctx ?fix code span message =
  ctx.diags := Diagnostic.error ~code ~span ?fix message :: !(ctx.diags)

let check_import_shadow ctx name span =
  if ctx.in_fn_body && List.mem_assoc name ctx.import_aliases then
    error ctx "E0201" span
      ("local declaration `" ^ name ^ "` shadows an import binding")

(* Narrowing entries carry a validity cell so assignment, shadowing, or
   address-of in any nested block invalidates the narrowed type for all
   later reads, including after the enclosing branch (D-ERR-3). Branch
   entries are fresh cells consed over outer entries, so invalidating in
   one branch does not kill the sibling branch's own entry. *)
let invalidate_narrowing_name ctx name =
  List.iter
    (fun (_, _, facts, valid) ->
      if
        List.exists
          (fun (n, _, _, _, _, _) ->
            n = name || String.starts_with ~prefix:(name ^ ".") n)
          facts
      then valid := false)
    ctx.guard_aliases;
  List.iter
    (fun (n, _, valid, _) ->
      if n = name || String.starts_with ~prefix:(name ^ ".") n then
        valid := false)
    ctx.narrowing;
  List.iter
    (fun (n, _, valid, _) ->
      if n = name || String.starts_with ~prefix:(name ^ ".") n then
        valid := false)
    ctx.excluded_variants

(* Binding-identity narrowing: an entry applies only while the innermost
   symbol for the name is the narrowed binding itself, so shadowing hides
   it and leaving the shadow scope restores it. Assignment invalidates
   only the entry for the binding actually assigned. *)
let invalidate_narrowing ctx env name =
  match Name_res.lookup env name with
  | Some sym ->
      List.iter
        (fun (_, _, facts, valid) ->
          if
            List.exists
              (fun (n, _, _, span, _, _) ->
                (n = name || String.starts_with ~prefix:(name ^ ".") n)
                && span = sym.Name_res.sspan)
              facts
          then valid := false)
        ctx.guard_aliases;
      List.iter
        (fun (n, _, valid, span) ->
          if
            (n = name || String.starts_with ~prefix:(name ^ ".") n)
            && span = sym.Name_res.sspan
          then valid := false)
        ctx.narrowing;
      List.iter
        (fun (n, _, valid, span) ->
          if
            (n = name || String.starts_with ~prefix:(name ^ ".") n)
            && span = sym.Name_res.sspan
          then valid := false)
        ctx.excluded_variants
  | None -> invalidate_narrowing_name ctx name

(* Exact-entry invalidation, for address-of a subplace: taking [&h.u.inner]
   must kill narrowing of [h.u] itself without killing sibling entries
   such as [h.v]. Callers invalidate every ancestor key of the place. *)
let invalidate_narrowing_exact ctx env name =
  let root =
    match String.index_opt name '.' with
    | Some i -> String.sub name 0 i
    | None -> name
  in
  match Name_res.lookup env root with
  | Some sym ->
      List.iter
        (fun (n, _, valid, span) ->
          if n = name && span = sym.Name_res.sspan then valid := false)
        ctx.narrowing;
      List.iter
        (fun (n, _, valid, span) ->
          if n = name && span = sym.Name_res.sspan then valid := false)
        ctx.excluded_variants
  | None ->
      List.iter
        (fun (n, _, valid, _) -> if n = name then valid := false)
        ctx.narrowing;
      List.iter
        (fun (n, _, valid, _) -> if n = name then valid := false)
        ctx.excluded_variants

let narrowing_ty ctx env name =
  match Name_res.lookup env name with
  | Some sym -> (
      match
        List.find_opt
          (fun (n, _, valid, span) ->
            n = name && !valid && span = sym.Name_res.sspan)
          ctx.narrowing
      with
      | Some (_, ty, _, _) -> Some ty
      | None -> None)
  | None -> None

let rec narrowing_of ctx env cond =
  (* @is_error(name) narrowing (D-ERR-3), optionally negated. Returns
     (name, then_ty, else_ty, binding_span). *)
  match cond.Va_syntax.Ast.edesc with
  | Va_syntax.Ast.Expr_unary (Va_syntax.Ast.Not, inner) -> (
      match narrowing_of ctx env inner with
      | Some (name, then_ty, else_ty, span) ->
          Some (name, else_ty, then_ty, span)
      | None -> None)
  | Va_syntax.Ast.Expr_intrinsic
      ( { Va_syntax.Ast.name = "is_error"; _ },
        [ { Va_syntax.Ast.edesc = arg; _ } ] ) -> (
      let key_and_ty =
        match arg with
        | Va_syntax.Ast.Expr_name [ id ] -> (
            match Name_res.lookup env id.name with
            | Some sym -> Some (id.name, sym.sty, sym.sspan)
            | None -> None)
        | Va_syntax.Ast.Expr_field
            ({ Va_syntax.Ast.edesc = Va_syntax.Ast.Expr_name [ id ]; _ }, field)
          -> (
            match Name_res.lookup env id.name with
            | Some sym -> (
                let fields =
                  match sym.sty with
                  | Hir.Ty_record fields ->
                      List.map (fun (n, ty, _) -> (n, ty)) fields
                  | Hir.Ty_named path -> (
                      let sname =
                        match List.rev path with last :: _ -> last | [] -> ""
                      in
                      match
                        List.find_opt
                          (fun (n, _, _) -> n = sname)
                          ctx.decls.structs
                      with
                      | Some (_, fields, _) ->
                          List.map
                            (fun (f : Hir.field) -> (f.Hir.fname, f.Hir.fty))
                            fields
                      | None -> [])
                  | _ -> []
                in
                match List.assoc_opt field.name fields with
                | Some ty -> Some (id.name ^ "." ^ field.name, ty, sym.sspan)
                | None -> None)
            | None -> None)
        | _ -> None
      in
      match key_and_ty with
      | Some (key, declared_ty, bspan) -> (
          match declared_ty with
          | Hir.Ty_error_union (success, set) ->
              let err_ty =
                match set with
                | [ single ] -> Hir.Ty_named single
                | _ -> Hir.Ty_error
              in
              Some (key, err_ty, success, bspan)
          | _ -> None)
      | None -> None)
  | _ -> None

let narrowing_active ctx env name =
  narrowing_ty ctx env name <> None
  || List.exists (fun (n, _, valid, _) -> n = name && !valid) ctx.narrowing

(* Names assigned, shadow-bound, or address-taken anywhere in a block.
   Loop bodies pre-invalidate narrowing for these names: the back edge
   makes a late assignment visible to early reads on the next iteration. *)
let mutated_names (root : Va_syntax.Ast.block) : string list =
  let module Ast = Va_syntax.Ast in
  let acc = ref [] in
  let add name = acc := name :: !acc in
  let rec root_name (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_name [ id ] -> add id.Ast.name
    | Ast.Expr_field (recv, _)
    | Ast.Expr_tuple_index (recv, _)
    | Ast.Expr_unary (Ast.Deref, recv) ->
        root_name recv
    | Ast.Expr_index (recv, idx) ->
        root_name recv;
        expr idx
    | Ast.Expr_slice (recv, lo, hi, _) ->
        root_name recv;
        Option.iter expr lo;
        Option.iter expr hi
    | _ -> expr e
  and pattern_names (p : Ast.pattern) =
    match p.Ast.pat_desc with
    | Ast.Pat_name id -> add id.Ast.name
    | Ast.Pat_tuple pats -> List.iter pattern_names pats
    | Ast.Pat_record (_, fields) ->
        List.iter (fun (_, sub) -> Option.iter pattern_names sub) fields
    | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
    | Ast.Pat_type _ | Ast.Pat_invalid ->
        ()
  and expr (e : Ast.expr) =
    match e.Ast.edesc with
    | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_name _
    | Ast.Expr_dot_shorthand _ | Ast.Expr_type _ | Ast.Expr_invalid
    | Ast.Expr_unreachable ->
        ()
    | Ast.Expr_unary (Ast.Addr, operand) -> root_name operand
    | Ast.Expr_unary (_, operand) -> expr operand
    | Ast.Expr_binary (_, a, b) ->
        expr a;
        expr b
    | Ast.Expr_range (a, b, _) ->
        Option.iter expr a;
        Option.iter expr b
    | Ast.Expr_call (callee, args) ->
        expr callee;
        List.iter (fun (a : Ast.arg) -> expr a.Ast.arg_expr) args
    | Ast.Expr_field (recv, _)
    | Ast.Expr_tuple_index (recv, _)
    | Ast.Expr_propagate recv
    | Ast.Expr_unwrap_optional recv ->
        expr recv
    | Ast.Expr_index (recv, idx) ->
        expr recv;
        expr idx
    | Ast.Expr_slice (recv, lo, hi, _) ->
        expr recv;
        Option.iter expr lo;
        Option.iter expr hi
    | Ast.Expr_list es -> List.iter expr es
    | Ast.Expr_vec (_, es) -> List.iter expr es
    | Ast.Expr_record (_, fields) -> List.iter (fun (_, e) -> expr e) fields
    | Ast.Expr_block b | Ast.Expr_unsafe b | Ast.Expr_comptime b -> block b
    | Ast.Expr_if ife -> (
        expr ife.Ast.if_cond;
        Option.iter (fun id -> add id.Ast.name) ife.Ast.if_capture;
        block ife.Ast.if_then;
        match ife.Ast.if_else with
        | Some (Ast.Else_block b) -> block b
        | Some (Ast.Else_if e) -> expr e
        | None -> ())
    | Ast.Expr_switch (scrut, arms) ->
        expr scrut;
        List.iter
          (fun (arm : Ast.arm) ->
            List.iter (fun id -> add id.Ast.name) arm.Ast.arm_payload;
            Option.iter expr arm.Ast.arm_guard;
            block arm.Ast.arm_body)
          arms
    | Ast.Expr_while (_, cond, capture, body) ->
        expr cond;
        Option.iter (fun id -> add id.Ast.name) capture;
        block body
    | Ast.Expr_closure _ -> ()
    | Ast.Expr_intrinsic (_, args) -> List.iter expr args
    | Ast.Expr_asm (_, operands) -> List.iter (fun (e, _) -> expr e) operands
  and block (b : Ast.block) = List.iter stmt b.Ast.bstmts
  and stmt (s : Ast.stmt) =
    match s.Ast.sdesc with
    | Ast.Stmt_decl item -> (
        match item.Ast.idesc with
        | Ast.Item_binding b ->
            Option.iter expr b.Ast.binit;
            pattern_names b.Ast.bpattern
        | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
        | Ast.Item_type_alias _ | Ast.Item_test _ | Ast.Item_comptime _
        | Ast.Item_invalid ->
            ())
    | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> expr e
    | Ast.Stmt_assign (target, _, rhs) ->
        (match target with
        | Ast.Target_expr place -> root_name place
        | Ast.Target_pattern pat -> pattern_names pat);
        expr rhs
    | Ast.Stmt_return e | Ast.Stmt_break (_, e) -> Option.iter expr e
    | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()
    | Ast.Stmt_for (_, pat, iterable, body) ->
        expr iterable;
        pattern_names pat;
        block body
  in
  block root;
  !acc

(* Nominal identity of an imported type is module-qualified: [a.P] and
   [b.P] are different types even with identical fields. The qualifier is
   the normalized import path, so "./a", "a", and "a.va" agree. Local
   types stay bare ([P]), which keeps single-file HIR unchanged. *)
let normalize_module_id literal =
  let rec strip_dot_slash s =
    if String.starts_with ~prefix:"./" s then
      strip_dot_slash (String.sub s 2 (String.length s - 2))
    else s
  in
  let s = strip_dot_slash literal in
  if String.ends_with ~suffix:".va" s then String.sub s 0 (String.length s - 3)
  else s

let module_id_of_alias ctx alias =
  match List.assoc_opt alias ctx.import_aliases with
  | Some literal -> (
      match List.assoc_opt literal ctx.module_ids with
      | Some canonical -> canonical
      | None -> normalize_module_id literal)
  | None -> alias

(* Imported declarations are keyed by qualified identity; the separator
   cannot appear in an identifier or import path segment written by a
   user, so keys never collide with bare names. *)
let imported_key module_id name = module_id ^ "\x00" ^ name

let imported_lookup entries module_id name =
  match List.assoc_opt (imported_key module_id name) entries with
  | Some _ as found -> found
  | None -> (
      match List.assoc_opt name entries with
      | Some _ as found -> found
      | None ->
          (* Fallback for declaration lists whose owner could not be
             determined exactly (transitive duplicates): match by bare
             type name so layout/field lookup still works. Identity is
             carried by the type path itself, not by this lookup. *)
          List.find_map
            (fun (key, value) ->
              match String.split_on_char '\x00' key with
              | [ _; n ] when n = name -> Some value
              | _ -> None)
            entries)

let diagnostics ctx =
  let seen_unknown = ref [] in
  List.filter
    (fun (d : Diagnostic.t) ->
      if String.starts_with ~prefix:"unknown type `" d.message then
        let name =
          match String.split_on_char '`' d.message with
          | _ :: name :: _ -> name
          | _ -> d.message
        in
        if List.mem name !seen_unknown then false
        else (
          seen_unknown := name :: !seen_unknown;
          true)
      else true)
    (List.rev !(ctx.diags))

let has_errors ctx =
  List.exists
    (fun d ->
      d.Diagnostic.severity = Diagnostic.Error
      && not (String.starts_with ~prefix:"W" d.Diagnostic.code))
    !(ctx.diags)

(* Like [imported_lookup] but without the bare-name fallback, for cases
   where returning another module's declaration would change meaning. *)
let imported_lookup_exact entries module_id name =
  match List.assoc_opt (imported_key module_id name) entries with
  | Some _ as found -> found
  | None -> List.assoc_opt name entries
