module Ast = Va_syntax.Ast
module D = Va_base.Diagnostic

type template = {
  tname : string;
  titem : Ast.item;
  tsig : Ast.fn_sig;
  tbody : Ast.block;
  ttype_params : (string * int) list; (* name, parameter index *)
  tret_type : bool;
}

type state = {
  templates : template list;
  consts : (string * Typeck_comptime.value) list;
  layout : Ast.ty -> (int * int) option;
  offset : Ast.ty -> string -> int option;
  mutable diags : D.t list;
  mutable generated : Ast.item list;
  mutable cache : (string * string) list; (* key, generated name *)
  mutable structs : (string * Ast.field list) list;
  mutable struct_insts : (string * (string * Ast.ty list)) list;
  mutable aliases : (string * Ast.ty) list;
  mutable fn_decls : Typeck_comptime.fn_decl list;
  mutable instantiations : (string * string * Va_base.Span.t) list;
  mutable count : int;
  mutable capped : bool;
}

let max_instantiations = 256
let max_depth = 32
let max_value_nodes = 100_000
let error st span msg = st.diags <- D.error ~code:"E0322" ~span msg :: st.diags

let is_type_ty (ty : Ast.ty) =
  match ty.tdesc with Ast.Ty_name [ id ] -> id.name = "type" | _ -> false

let type_params_of (sig_ : Ast.fn_sig) =
  List.filter_map
    (fun (i, (p : Ast.param)) ->
      match (p.pdesc, p.pty) with
      | Ast.Param_name id, Some ty when is_type_ty ty -> Some (id.name, i)
      | _ -> None)
    (List.mapi (fun i p -> (i, p)) sig_.params)

let ret_is_type (sig_ : Ast.fn_sig) =
  match sig_.ret with Some ty -> is_type_ty ty | None -> false

let ident name span : Ast.ident = { Ast.name; nspan = span }

let ty_name name span : Ast.ty =
  { Ast.tdesc = Ast.Ty_name [ ident name span ]; tspan = span }

let rec pretty_ty (ty : Ast.ty) : string =
  match ty.tdesc with
  | Ast.Ty_name path -> String.concat "." (List.map (fun i -> i.Ast.name) path)
  | Ast.Ty_error -> "error"
  | Ast.Ty_optional t -> "?" ^ pretty_ty t
  | Ast.Ty_pointer t -> "*" ^ pretty_ty t
  | Ast.Ty_many_pointer t -> "[*]" ^ pretty_ty t
  | Ast.Ty_sentinel_pointer (_, t) -> "[*:0]" ^ pretty_ty t
  | Ast.Ty_slice t -> "[]" ^ pretty_ty t
  | Ast.Ty_array (len, t) ->
      "["
      ^ (match len.edesc with Ast.Expr_literal lit -> lit.ltext | _ -> "_")
      ^ "]" ^ pretty_ty t
  | Ast.Ty_tuple ts -> "[" ^ String.concat ", " (List.map pretty_ty ts) ^ "]"
  | Ast.Ty_record fields ->
      "{ "
      ^ String.concat ", "
          (List.map
             (fun (f : Ast.field) -> f.fname.name ^ ": " ^ pretty_ty f.fty)
             fields)
      ^ " }"
  | Ast.Ty_fn _ -> "fn(...)"
  | Ast.Ty_union ts -> String.concat " | " (List.map pretty_ty ts)
  | Ast.Ty_literal lit -> lit.ltext
  | Ast.Ty_null -> "null"
  | Ast.Ty_applied (path, args) ->
      String.concat "." (List.map (fun i -> i.Ast.name) path)
      ^ "("
      ^ String.concat ", " (List.map pretty_ty args)
      ^ ")"
  | Ast.Ty_invalid -> "_"

let rec encode_ty (ty : Ast.ty) : string =
  match ty.tdesc with
  | Ast.Ty_name path -> String.concat "_" (List.map (fun i -> i.Ast.name) path)
  | Ast.Ty_error -> "error"
  | Ast.Ty_optional t -> "opt_" ^ encode_ty t
  | Ast.Ty_pointer t -> "ptr_" ^ encode_ty t
  | Ast.Ty_many_pointer t -> "manyptr_" ^ encode_ty t
  | Ast.Ty_sentinel_pointer (_, t) -> "sentptr_" ^ encode_ty t
  | Ast.Ty_slice t -> "slice_" ^ encode_ty t
  | Ast.Ty_array (len, t) ->
      "arr"
      ^ (match len.edesc with Ast.Expr_literal lit -> lit.ltext | _ -> "n")
      ^ "_" ^ encode_ty t
  | Ast.Ty_tuple ts -> "tuple_" ^ String.concat "_" (List.map encode_ty ts)
  | Ast.Ty_record fields ->
      "record_"
      ^ String.concat "_"
          (List.map
             (fun (f : Ast.field) -> f.fname.name ^ "_" ^ encode_ty f.fty)
             fields)
  | Ast.Ty_fn _ -> "fn"
  | Ast.Ty_union ts -> "union_" ^ String.concat "_" (List.map encode_ty ts)
  | Ast.Ty_literal lit ->
      "lit_"
      ^ String.map
          (fun c ->
            if
              (c >= 'a' && c <= 'z')
              || (c >= 'A' && c <= 'Z')
              || (c >= '0' && c <= '9')
            then c
            else '_')
          lit.ltext
  | Ast.Ty_null -> "null"
  | Ast.Ty_applied (path, args) ->
      String.concat "_" (List.map (fun i -> i.Ast.name) path)
      ^ "_"
      ^ String.concat "_" (List.map encode_ty args)
  | Ast.Ty_invalid -> "invalid"

let mangled name args = name ^ "$" ^ String.concat "$" (List.map encode_ty args)

let display name args =
  name ^ "(" ^ String.concat ", " (List.map pretty_ty args) ^ ")"

(* ---- compile-time value materialization ---- *)

let rec value_nodes = function
  | Typeck_comptime.VInt _ | VFloat _ | VBool _ -> 1
  | VStr s -> 1 + String.length s
  | VArray elems -> 1 + List.fold_left (fun a v -> a + value_nodes v) 0 elems
  | VRecord (_, fields) ->
      1 + List.fold_left (fun a (_, v) -> a + value_nodes v) 0 fields

let rec ty_has_pointer (ty : Ast.ty) : bool =
  match ty.tdesc with
  | Ast.Ty_pointer _ | Ast.Ty_many_pointer _ | Ast.Ty_sentinel_pointer _ -> true
  | Ast.Ty_optional t | Ast.Ty_slice t -> ty_has_pointer t
  | Ast.Ty_array (_, t) -> ty_has_pointer t
  | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.exists ty_has_pointer ts
  | Ast.Ty_record fields ->
      List.exists (fun (f : Ast.field) -> ty_has_pointer f.fty) fields
  | Ast.Ty_applied (_, args) -> List.exists ty_has_pointer args
  | Ast.Ty_fn _ -> true
  | Ast.Ty_name _ | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null
  | Ast.Ty_invalid ->
      false

let lit_expr kind text span : Ast.expr =
  {
    Ast.edesc =
      Ast.Expr_literal { Ast.lkind = kind; ltext = text; lspan = span };
    espan = span;
  }

let rec expr_of_value span (v : Typeck_comptime.value) : Ast.expr =
  match v with
  | VInt n -> lit_expr Ast.Lit_int (Int64.to_string n) span
  | VFloat f -> lit_expr Ast.Lit_float (Printf.sprintf "%.17g" f) span
  | VBool b -> lit_expr Ast.Lit_bool (string_of_bool b) span
  | VStr s -> lit_expr Ast.Lit_string (Printf.sprintf "%S" s) span
  | VArray elems ->
      {
        Ast.edesc = Ast.Expr_list (List.map (expr_of_value span) elems);
        espan = span;
      }
  | VRecord (name, fields) ->
      {
        Ast.edesc =
          Ast.Expr_record
            ( Option.map
                (fun n ->
                  List.map (fun p -> ident p span) (String.split_on_char '.' n))
                name,
              List.map
                (fun (fname, fv) -> (ident fname span, expr_of_value span fv))
                fields );
        espan = span;
      }

(* ---- transformation ---- *)

type subst = (string * Ast.ty) list
type locals = (string * Ast.ty) list

type ops = {
  ty : state -> int -> subst -> Ast.ty -> Ast.ty;
  field : state -> int -> subst -> Ast.field -> Ast.field;
  sig_ : state -> int -> subst -> Ast.fn_sig -> Ast.fn_sig;
  pattern : state -> int -> subst -> Ast.pattern -> Ast.pattern;
  expr : state -> int -> subst -> locals -> Ast.expr -> Ast.expr;
  block : state -> int -> subst -> locals -> Ast.block -> Ast.block;
  item : state -> int -> subst -> Ast.item -> Ast.item;
  binding :
    state ->
    int ->
    subst ->
    locals ->
    Ast.binding ->
    Va_base.Span.t ->
    Ast.binding * Ast.stmt list;
  type_binding :
    state -> int -> subst -> Ast.binding -> Va_base.Span.t -> Ast.item option;
  instantiate_fn :
    state -> int -> template -> Ast.ty list -> Va_base.Span.t -> string;
  instantiate_type :
    state -> int -> template -> Ast.ty list -> Va_base.Span.t -> Ast.ty;
  type_args :
    state ->
    int ->
    subst ->
    template ->
    Ast.arg list ->
    Va_base.Span.t ->
    Ast.ty list option;
  value_args : template -> Ast.arg list -> Ast.arg list;
  receiver_ty : state -> locals -> Ast.expr -> Ast.ty option;
  layout : state -> Ast.ty -> (int * int) option;
  type_arg : state -> int -> subst -> Ast.expr -> Ast.ty option;
}

let template_of st name = List.find_opt (fun t -> t.tname = name) st.templates

let check_cap st span name =
  if st.count >= max_instantiations then (
    if not st.capped then (
      st.capped <- true;
      error st span
        ("too many type function instantiations (over "
        ^ string_of_int max_instantiations
        ^ ", latest was `" ^ name
        ^ "`). This usually means a type function keeps creating new types or \
           functions, for example by calling itself with a bigger type each \
           time"));
    false)
  else true

let is_materializable_ret st (ty : Ast.ty) : bool =
  match ty.tdesc with
  | Ast.Ty_record _ | Ast.Ty_array _ | Ast.Ty_slice _ | Ast.Ty_tuple _ -> true
  | Ast.Ty_name [ id ] -> (
      id.name = "str"
      || List.mem_assoc id.name st.structs
      ||
      match List.assoc_opt id.name st.aliases with
      | Some aliased -> (
          match aliased.tdesc with
          | Ast.Ty_record _ | Ast.Ty_array _ | Ast.Ty_slice _ | Ast.Ty_tuple _
            ->
              true
          | Ast.Ty_name [ target ] -> List.mem_assoc target.name st.structs
          | _ -> false)
      | None -> false)
  | _ -> false
