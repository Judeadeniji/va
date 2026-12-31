open Va_base
module Ast = Va_syntax.Ast

(* Shared lint walker state: bindings, scopes, allow bookkeeping, and
   the warn entry point that assigns each family its severity from the
   registry levels. *)

type binding = {
  bname : string;
  bspan : Span.t;
  bkind : string;
  mutable breads : int;
  bactive : Driver_lint_allow.record list;
  mutable bkw_fix : (Span.t * string) option;
  bvar : bool;
  bexempt_unused : bool;
  bhas_init : bool;
  bin_test : bool;
  bty : string option;
  mutable bwrites : int;
  mutable baddr : bool;
}

(* Why a trailing bare [return] is needless: the function returns
   nothing at all, or it returns success-or-error and falling off
   the end already returns success. The warning says which. *)
type void_return = Not_void | Pure_void | Void_error_union

type state = {
  config : Driver_lint_config.t;
  tracker : Driver_lint_allow.t;
  mutable active : Driver_lint_allow.record list;
  mutable declare_bindings : bool;
  mutable module_conditional : bool;
  mutable diags : Diagnostic.t list;
  mutable bindings : binding list;
  mutable scopes : (string * binding) list list;
  mutable narrowed : (string * bool) list;
  mutable loop_depth : int;
  mutable item_depth : int;
  mutable unsafe_depth : int;
  mutable fn_depth : int;
  mutable block_depth : int;
  mutable in_test : int;
  mutable mutable_globals : string list;
  mutable stmt_if : bool;
  mutable next_block_is_fn : bool;
  mutable fn_void : void_return;
  mutable cur_last : bool;
  mutable cur_fn_block : bool;
  mutable dup_spans : Span.t list;
}

let warn st ?fix code span message =
  let family =
    match Lint_family.of_code code with
    | Some f -> f.Lint_family.fname
    | None -> Lint_family.group_name
  in
  let level = Driver_lint_config.level_of st.config family in
  if code = "W0017" && st.in_test > 0 then
    (* Float equality is idiomatic in tests; an allow for it there
       still counts as used. *)
    ignore (Driver_lint_allow.suppresses st.tracker st.active family)
  else if code = "W0014" && List.mem span st.dup_spans then ()
  else if
    level <> Lint_family.Allow
    && not (Driver_lint_allow.suppresses st.tracker st.active family)
  then (
    if code = "W0014" then st.dup_spans <- span :: st.dup_spans;
    (* Enforced families default to deny, so they are errors. They
       travel in the warning channel so levels and #[allow] apply
       before the driver fails the build. Inside a test block a deny
       is capped at a warning; forbid is not. *)
    let make =
      match level with
      | Lint_family.Warn -> Diagnostic.warning
      | Lint_family.Deny when st.in_test > 0 -> Diagnostic.warning
      | Lint_family.Deny | Lint_family.Forbid -> Diagnostic.error
      | Lint_family.Allow -> Diagnostic.warning
    in
    st.diags <- make ~code ~span ?fix message :: st.diags)

let note_site st family =
  Driver_lint_allow.mark_used st.tracker st.active family

let lookup st name =
  let rec search = function
    | [] -> None
    | scope :: rest -> (
        match List.assoc_opt name scope with
        | Some b -> Some b
        | None -> search rest)
  in
  search st.scopes

let in_current_scope st name =
  match st.scopes with [] -> false | scope :: _ -> List.mem_assoc name scope

let declare ?(is_var = false) ?(exempt_unused = false) ?(has_init = true) ?ty st
    kind (id : Ast.ident) =
  let b =
    {
      bname = id.name;
      bspan = id.nspan;
      bkind = kind;
      breads = 0;
      bactive = st.active;
      bkw_fix = None;
      bvar = is_var;
      bexempt_unused = exempt_unused;
      bhas_init = has_init;
      bin_test = st.in_test > 0;
      bty = ty;
      bwrites = 0;
      baddr = false;
    }
  in
  let outer =
    match List.rev st.scopes with _module :: rest -> List.rev rest | [] -> []
  in
  let shadowed =
    List.exists (fun scope -> List.mem_assoc id.name scope) outer
    && not (in_current_scope st id.name)
  in
  if (not (String.starts_with ~prefix:"_" id.name)) && shadowed then
    warn st "W0006" id.nspan
      (Printf.sprintf
         "`%s` shadows an outer binding with the same name; rename one of them \
          so reads cannot be mistaken for the outer `%s`"
         id.name id.name);
  (match st.scopes with
  | scope :: rest -> st.scopes <- ((id.name, b) :: scope) :: rest
  | [] -> st.scopes <- [ [ (id.name, b) ] ]);
  st.bindings <- b :: st.bindings;
  b

let mark_read st name =
  (* Conditional top-level branches may declare the same name once per
     target; a read uses whichever alternative was selected. *)
  let rec search = function
    | [] -> ()
    | scope :: rest ->
        let hits = List.filter (fun (n, _) -> n = name) scope in
        if hits = [] then search rest
        else List.iter (fun (_, b) -> b.breads <- b.breads + 1) hits
  in
  search st.scopes

let names_with_ty st tys =
  List.concat_map
    (List.filter_map (fun (name, b) ->
         match b.bty with
         | Some ty when List.mem ty tys -> Some name
         | _ -> None))
    st.scopes

let ty_of_name st name =
  match lookup st name with Some b -> b.bty | None -> None

let warn_empty st (blk : Ast.block) what =
  if blk.bstmts = [] then
    warn st "W0018" blk.bspan
      (Printf.sprintf
         "this %s block is empty; remove it or write the code it was meant to \
          hold"
         what)

let with_scope st f =
  st.scopes <- [] :: st.scopes;
  let saved_narrowed = st.narrowed in
  f ();
  st.narrowed <- saved_narrowed;
  st.scopes <- (match st.scopes with _ :: rest -> rest | [] -> [])

let with_allow st item f =
  let saved = st.active in
  st.active <- Driver_lint_allow.records_of_item st.tracker item @ st.active;
  f ();
  st.active <- saved

let make_state config tracker =
  {
    config;
    tracker;
    active = [];
    declare_bindings = false;
    module_conditional = false;
    diags = [];
    bindings = [];
    scopes = [ [] ];
    narrowed = [];
    loop_depth = 0;
    item_depth = 0;
    unsafe_depth = 0;
    fn_depth = 0;
    block_depth = 0;
    in_test = 0;
    mutable_globals = [];
    stmt_if = false;
    next_block_is_fn = false;
    fn_void = Not_void;
    cur_last = false;
    cur_fn_block = false;
    dup_spans = [];
  }

let rec root_name (e : Ast.expr) =
  match e.edesc with
  | Ast.Expr_name [ id ] -> Some id.name
  | Ast.Expr_field (base, _)
  | Ast.Expr_index (base, _)
  | Ast.Expr_tuple_index (base, _)
  | Ast.Expr_unary (Ast.Deref, base) ->
      root_name base
  | _ -> None

let mark_root_write st e =
  match root_name e with
  | Some name -> (
      match lookup st name with
      | Some b -> b.bwrites <- b.bwrites + 1
      | None -> ())
  | None -> ()

(* Taking the address of a place rooted at a binding, or slicing it,
   needs the binding to stay [var]: a [const] root makes the pointer
   or slice read-only, so the needless-var warning must stay silent. *)
let mark_root_addr st e =
  match root_name e with
  | Some name -> (
      match lookup st name with Some b -> b.baddr <- true | None -> ())
  | None -> ()

let ret_void_kind (ret : Ast.ty option) : void_return =
  match ret with
  | None -> Pure_void
  | Some ty -> (
      match ty.tdesc with
      | Ast.Ty_union members ->
          if
            List.exists
              (fun m -> Driver_lint_expr.ty_simple_name m = Some "void")
              members
          then if List.length members > 1 then Void_error_union else Pure_void
          else Not_void
      | _ ->
          if Driver_lint_expr.ty_simple_name ty = Some "void" then Pure_void
          else Not_void)
