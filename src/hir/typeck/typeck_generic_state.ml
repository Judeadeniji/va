module Ast = Va_syntax.Ast
module D = Va_base.Diagnostic

type template = {
  tname : string;
  tkey : string;
  (* Identity: bare name locally, canonical module ^ "\x00" ^ name when
     imported, so diamond imports share one instantiation. *)
  tdisplay : string;
  tmodule : string option;
  tenv_members : string list;
  tenv_imports : (string * string) list;
  tvis : Ast.visibility;
  titem : Ast.item;
  tsig : Ast.fn_sig;
  tbody : Ast.block;
  ttype_params : (string * int) list; (* name, parameter index *)
  towner : Ast.ty option; (* method owner head pattern, if any *)
  tbinders : string list; (* owner head binder names *)
  tret_type : bool;
}

type state = {
  templates : template list;
  imported_paths : (string list * template) list;
  alias_paths : (string list * string) list;
  current_module : string option;
  mutable env : template option;
  consts : (string * Typeck_comptime.value) list;
  layout : Ast.ty -> (int * int) option;
  offset : Ast.ty -> string -> int option;
  type_pred : string -> Ast.ty -> bool option;
  mem_gate :
    (string * Ast.field list) list ->
    string ->
    Ast.ty list ->
    Va_base.Span.t ->
    Va_base.Diagnostic.t list;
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
  decl_tys : (string * Ast.ty list) list;
  imported_fn_rets : (string * string * Ast.ty) list;
  imported_specs : (string * string * Ast.fn_sig) list;
  (* canonical module, specialization symbol, signature *)
  (* canonical module, member name, declared return type *)
  imported_field_tys : (string * string * string * Ast.ty) list;
  (* canonical module, struct name, field name, declared field type *)
  mutable span_stack : Va_base.Span.t list;
  mutable reported_formations : (string * Va_base.Span.t * string) list;
  mutable ret_ty : Ast.ty option;
  must_consume_decls : Hir.must_consume_decl list;
}

(* Type identity during generic expansion: type bindings expand to
   their target, then written types compare structurally. Concrete
   types are already substituted and mangled by this point, so this
   agrees with the checker's semantic identity. *)
let ast_type_eq st (a : Ast.ty) (b : Ast.ty) : bool option =
  let rec expand seen (ty : Ast.ty) : Ast.ty =
    let mk desc = { Ast.tdesc = desc; tspan = ty.tspan } in
    match ty.tdesc with
    | Ast.Ty_name [ id ] when not (List.mem id.name seen) -> (
        match List.assoc_opt id.name st.aliases with
        | Some target -> expand (id.name :: seen) target
        | None -> ty)
    | Ast.Ty_optional t -> mk (Ast.Ty_optional (expand seen t))
    | Ast.Ty_pointer t -> mk (Ast.Ty_pointer (expand seen t))
    | Ast.Ty_many_pointer t -> mk (Ast.Ty_many_pointer (expand seen t))
    | Ast.Ty_sentinel_pointer (sentinel, t) ->
        mk (Ast.Ty_sentinel_pointer (sentinel, expand seen t))
    | Ast.Ty_slice (is_const, t) -> mk (Ast.Ty_slice (is_const, expand seen t))
    | Ast.Ty_array (len, t) -> mk (Ast.Ty_array (len, expand seen t))
    | Ast.Ty_tuple ts -> mk (Ast.Ty_tuple (List.map (expand seen) ts))
    | Ast.Ty_union ts -> mk (Ast.Ty_union (List.map (expand seen) ts))
    | Ast.Ty_applied (path, args) ->
        mk (Ast.Ty_applied (path, List.map (expand seen) args))
    | Ast.Ty_record fields ->
        mk
          (Ast.Ty_record
             (List.map
                (fun (f : Ast.field) -> { f with Ast.fty = expand seen f.fty })
                fields))
    | _ -> ty
  in
  Some (Typeck_comptime.ast_ty_equal (expand [] a) (expand [] b))

let max_instantiations = 256
let max_depth = 32
let max_value_nodes = 100_000
let error st span msg = st.diags <- D.error ~code:"E0322" ~span msg :: st.diags

let error_code st code span msg =
  st.diags <- D.error ~code ~span msg :: st.diags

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

(* Display name for one path segment. A segment that is a canonical
   module identity (internal [\x00]-prefixed, or a defining path)
   displays as the name that identity is known by here: the import
   alias path that resolves to it, the defining template's import
   alias for it, or a visible template's display prefix. The entry
   file name is never consulted, so a package displays as its alias
   whatever its entry file is called. A canonical identity with no
   known name here (a transitive module nothing in scope names)
   falls back to its file stem; the identity itself carries no
   display name to do better with. *)
let pretty_segment st name =
  let canonical =
    if String.length name > 0 && name.[0] = '\x00' then
      Some (String.sub name 1 (String.length name - 1))
    else if String.contains name '/' then Some name
    else None
  in
  match canonical with
  | None -> name
  | Some canonical -> (
      let alias_display =
        st.alias_paths
        |> List.filter_map (fun (prefix, target) ->
            if target = canonical then Some prefix else None)
        |> List.sort (fun a b -> compare (List.length a) (List.length b))
        |> function
        | prefix :: _ -> Some (String.concat "." prefix)
        | [] -> None
      in
      let env_display =
        match st.env with
        | Some t ->
            List.find_map
              (fun (alias, target) ->
                if target = canonical then Some alias else None)
              t.tenv_imports
        | None -> None
      in
      let template_display =
        List.find_map
          (fun t ->
            if t.tmodule = Some canonical then
              match String.rindex_opt t.tdisplay '.' with
              | Some i -> Some (String.sub t.tdisplay 0 i)
              | None -> None
            else None)
          st.templates
      in
      match (alias_display, env_display, template_display) with
      | Some display, _, _ | None, Some display, _ | None, None, Some display ->
          display
      | None, None, None ->
          let base =
            match List.rev (String.split_on_char '/' canonical) with
            | file :: _ -> file
            | [] -> canonical
          in
          if String.ends_with ~suffix:".va" base then
            String.sub base 0 (String.length base - 3)
          else base)

let rec pretty_ty st (ty : Ast.ty) : string =
  match ty.tdesc with
  | Ast.Ty_name path ->
      String.concat "." (List.map (fun i -> pretty_segment st i.Ast.name) path)
  | Ast.Ty_error -> "error"
  | Ast.Ty_optional t -> "?" ^ pretty_ty st t
  | Ast.Ty_pointer t -> "*" ^ pretty_ty st t
  | Ast.Ty_many_pointer t -> "[*]" ^ pretty_ty st t
  | Ast.Ty_sentinel_pointer (_, t) -> "[*:0]" ^ pretty_ty st t
  | Ast.Ty_slice (is_const, t) ->
      (if is_const then "[]const " else "[]") ^ pretty_ty st t
  | Ast.Ty_array (len, t) ->
      "["
      ^ (match len.edesc with Ast.Expr_literal lit -> lit.ltext | _ -> "_")
      ^ "]" ^ pretty_ty st t
  | Ast.Ty_tuple ts ->
      "[" ^ String.concat ", " (List.map (pretty_ty st) ts) ^ "]"
  | Ast.Ty_record fields ->
      "{ "
      ^ String.concat ", "
          (List.map
             (fun (f : Ast.field) -> f.fname.name ^ ": " ^ pretty_ty st f.fty)
             fields)
      ^ " }"
  | Ast.Ty_fn _ -> "fn(...)"
  | Ast.Ty_union ts -> String.concat " | " (List.map (pretty_ty st) ts)
  | Ast.Ty_literal lit -> lit.ltext
  | Ast.Ty_null -> "null"
  | Ast.Ty_applied (path, args) ->
      String.concat "." (List.map (fun i -> pretty_segment st i.Ast.name) path)
      ^ "("
      ^ String.concat ", " (List.map (pretty_ty st) args)
      ^ ")"
  | Ast.Ty_invalid -> "_"

(* A module segment in its canonical forms names the same module as
   the written alias: [.fs.<hash>] and the internal canonical
   identity of the fs package both encode as [fs], so an annotated
   [List(fs.File)] and the instantiation produced inside a generic
   body are one type, not an identity mismatch. *)
let canonical_segment name =
  let stdlib_pkg_of_path path =
    let segments = String.split_on_char '/' path in
    let known pkg =
      List.mem pkg
        [
          "backdrop";
          "collections";
          "debug";
          "fmt";
          "fs";
          "io";
          "math";
          "mem";
          "os";
          "process";
          "string";
          "sync";
          "sys";
          "testing";
          "thread";
          "time";
        ]
    in
    let rec after_stdlib = function
      | "stdlib" :: pkg :: _ when known pkg -> Some pkg
      | _ :: rest -> after_stdlib rest
      | [] -> None
    in
    match segments with
    | pkg :: "src" :: _ :: _ when known pkg ->
        (* Canonical identity of an implementation module, nested
           ones included: [mem/src/heap/gpa.va] is [mem]. *)
        Some pkg
    | _ -> (
        match after_stdlib segments with
        | Some _ as pkg -> pkg
        | None -> (
            match List.rev segments with
            | _file :: "src" :: pkg :: _ when known pkg -> Some pkg
            | ("lib.va" | "index.va") :: pkg :: _ when known pkg -> Some pkg
            | _ -> None))
  in
  if String.length name > 0 && name.[0] = '\x00' then
    let identity = String.sub name 1 (String.length name - 1) in
    if String.contains identity '/' then
      match stdlib_pkg_of_path identity with Some pkg -> pkg | None -> name
    else identity
  else if String.starts_with ~prefix:"." name then
    match String.split_on_char '.' name with
    | "" :: pkg :: _ :: _ -> pkg
    | _ -> name
  else name

let encode_segment name =
  let name = canonical_segment name in
  let clean =
    String.map
      (fun c ->
        if
          (c >= 'a' && c <= 'z')
          || (c >= 'A' && c <= 'Z')
          || (c >= '0' && c <= '9')
          || c = '_'
        then c
        else '_')
      name
  in
  if clean = name then name
  else clean ^ "_h" ^ String.sub (Digest.to_hex (Digest.string name)) 0 8

let rec encode_ty (ty : Ast.ty) : string =
  match ty.tdesc with
  | Ast.Ty_name path ->
      String.concat "_" (List.map (fun i -> encode_segment i.Ast.name) path)
  | Ast.Ty_error -> "error"
  | Ast.Ty_optional t -> "opt_" ^ encode_ty t
  | Ast.Ty_pointer t -> "ptr_" ^ encode_ty t
  | Ast.Ty_many_pointer t -> "manyptr_" ^ encode_ty t
  | Ast.Ty_sentinel_pointer (_, t) -> "sentptr_" ^ encode_ty t
  | Ast.Ty_slice (is_const, t) ->
      (if is_const then "cslice_" else "slice_") ^ encode_ty t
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
      String.concat "_" (List.map (fun i -> encode_segment i.Ast.name) path)
      ^ "_"
      ^ String.concat "_" (List.map encode_ty args)
  | Ast.Ty_invalid -> "invalid"

let mangled name args = name ^ "$" ^ String.concat "$" (List.map encode_ty args)

let display st name args =
  name ^ "(" ^ String.concat ", " (List.map (pretty_ty st) args) ^ ")"

let mangled_template t args =
  match t.tmodule with
  | None -> mangled t.tname args
  | Some canonical ->
      let hash = String.sub (Digest.to_hex (Digest.string canonical)) 0 8 in
      t.tname ^ "$" ^ hash ^ "$" ^ String.concat "$" (List.map encode_ty args)

let display_template st t args = display st t.tdisplay args
let internal_segment canonical = "\x00" ^ canonical

(* Rewrite a name path written inside a template body so it resolves in
   the importer: bare defining-module members and the defining
   module's import aliases become internal canonical paths. The
   leading NUL cannot be written by users, so visibility checks treat
   these as trusted defining-module references. *)
let qualify_path st names =
  let rec take n xs =
    if n <= 0 then []
    else match xs with [] -> [] | x :: rest -> x :: take (n - 1) rest
  in
  let rec drop n xs =
    if n <= 0 then xs
    else match xs with [] -> [] | _ :: rest -> drop (n - 1) rest
  in
  let alias_match =
    List.fold_left
      (fun best (prefix, canonical) ->
        let n = List.length prefix in
        if n > 0 && n < List.length names && take n names = prefix then
          match best with
          | Some (m, _) when m >= n -> best
          | _ -> Some (n, canonical)
        else best)
      None st.alias_paths
  in
  (* Inside a foreign template body, the defining module's imports
     win over the importer's aliases: [mem] there means the mem the
     template author imported, with trusted visibility. *)
  let env_qualified =
    match st.env with
    | None -> None
    | Some t when t.tmodule = st.current_module -> None
    | Some t -> (
        match names with
        | [ name ] -> (
            match t.tmodule with
            | Some canonical
              when List.mem name t.tenv_members
                   || (canonical = "thread"
                      || String.starts_with ~prefix:"thread/" canonical)
                      && (name = "spawn" || name = "scope") ->
                (* [spawn]/[scope] are compiler forms of the thread
                   package itself, so a generic defined there names
                   them bare and they qualify like members. *)
                Some [ internal_segment canonical; name ]
            | _ -> None)
        | head :: rest -> (
            (* Imports win over members: an import alias is also a
               member binding, and [mem.Allocator] inside a
               collections template means the imported mem, not a
               member of collections. A path rooted at a plain
               defining-module member, such as
               [PanicError.Panicked], qualifies as a whole. *)
            match List.assoc_opt head t.tenv_imports with
            | Some canonical -> Some (internal_segment canonical :: rest)
            | None -> (
                match t.tmodule with
                | Some canonical when List.mem head t.tenv_members ->
                    Some (internal_segment canonical :: head :: rest)
                | _ -> None))
        | [] -> None)
  in
  match env_qualified with
  | Some qualified -> qualified
  | None -> (
      match alias_match with
      | Some (n, canonical)
        when List.mem canonical
               [
                 "builtin";
                 "mem";
                 "collections";
                 "string";
                 "fmt";
                 "io";
                 "fs";
                 "math";
                 "os";
                 "process";
                 "time";
                 "thread";
                 "sync";
                 "backdrop";
                 "testing";
                 "debug";
                 "sys";
               ] ->
          (* Standard library identity is the package name. Mark it
             internal so the checker knows this path came through an
             import alias, not a bare package name written in source:
             bare [io.IoError] is an unknown-name error, while
             [i.IoError] through [const i = @import("io")] is not. *)
          internal_segment canonical :: drop n names
      | Some (n, canonical) -> canonical :: drop n names
      | None -> names)

(* ---- compile-time value materialization ---- *)

let rec value_nodes = function
  | Typeck_comptime.VInt _ | VFloat _ | VBool _ -> 1
  | VStr s -> 1 + String.length s
  | VArray elems -> 1 + List.fold_left (fun a v -> a + value_nodes v) 0 elems
  | VVec (_, elems) -> 1 + List.fold_left (fun a v -> a + value_nodes v) 0 elems
  | VRecord (_, fields) ->
      1 + List.fold_left (fun a (_, v) -> a + value_nodes v) 0 fields

let rec ty_has_pointer (ty : Ast.ty) : bool =
  match ty.tdesc with
  | Ast.Ty_pointer _ | Ast.Ty_many_pointer _ | Ast.Ty_sentinel_pointer _ -> true
  | Ast.Ty_optional t | Ast.Ty_slice (_, t) -> ty_has_pointer t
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

(* Materialize a compile-time value as a literal expression. The
   expected type guides the ambiguous cases: the evaluator represents
   [null], [void], and enum variants as empty records, and only the
   type tells a variant ([E.Bad] in an error union) from an empty
   struct literal. Without this, a const tuple containing an optional
   or error member materialized as a record literal named [null] or
   [E.Bad] and failed checking as an unknown struct. *)
let rec expr_of_value st span (ty : Ast.ty option) (v : Typeck_comptime.value) :
    Ast.expr =
  let name_expr path =
    {
      Ast.edesc = Ast.Expr_name (List.map (fun p -> ident p span) path);
      espan = span;
    }
  in
  match v with
  | VInt n -> lit_expr Ast.Lit_int (Int64.to_string n) span
  | VFloat f -> lit_expr Ast.Lit_float (Printf.sprintf "%.17g" f) span
  | VBool b -> lit_expr Ast.Lit_bool (string_of_bool b) span
  | VStr s -> lit_expr Ast.Lit_string (Printf.sprintf "%S" s) span
  | VArray elems ->
      let elem_tys =
        match ty with
        | Some { Ast.tdesc = Ast.Ty_tuple ts; _ }
          when List.length ts = List.length elems ->
            List.map Option.some ts
        | Some { Ast.tdesc = Ast.Ty_array (_, t) | Ast.Ty_slice (_, t); _ } ->
            List.map (fun _ -> Some t) elems
        | Some { Ast.tdesc = Ast.Ty_optional t; _ } ->
            List.map (fun _ -> Some t) elems
        | _ -> List.map (fun _ -> None) elems
      in
      {
        Ast.edesc =
          Ast.Expr_list
            (List.map2 (fun t e -> expr_of_value st span t e) elem_tys elems);
        espan = span;
      }
  | VVec (_, elems) -> (
      match ty with
      | Some
          ({ Ast.tdesc = Ast.Ty_applied ([ vec_id ], [ lane_ty; _ ]); _ } as
           vec_ty)
        when vec_id.name = "vec" ->
          {
            Ast.edesc =
              Ast.Expr_vec
                ( vec_ty,
                  List.map
                    (fun e -> expr_of_value st span (Some lane_ty) e)
                    elems );
            espan = span;
          }
      | _ ->
          {
            Ast.edesc =
              Ast.Expr_list
                (List.map (fun e -> expr_of_value st span None e) elems);
            espan = span;
          })
  | VRecord (Some "null", []) -> { Ast.edesc = Ast.Expr_null; espan = span }
  | VRecord (Some "void", []) -> name_expr [ "void" ]
  | VRecord (name, []) ->
      let path =
        match name with Some n -> String.split_on_char '.' n | None -> []
      in
      let last = match List.rev path with x :: _ -> x | [] -> "" in
      let is_empty_struct =
        match List.assoc_opt last st.structs with
        | Some [] -> true
        | _ -> (
            match ty with
            | Some { Ast.tdesc = Ast.Ty_name ids; _ } -> (
                (match List.rev ids with
                  | id :: _ -> id.Ast.name = last
                  | [] -> false)
                && (not (List.mem_assoc last st.structs))
                && List.length path = 1
                &&
                match ty with
                | Some { Ast.tdesc = Ast.Ty_union _; _ } -> false
                | _ -> true)
            | _ -> false)
      in
      if name = None || is_empty_struct then
        {
          Ast.edesc =
            Ast.Expr_record
              ( Option.map
                  (fun n ->
                    List.map
                      (fun p -> ident p span)
                      (String.split_on_char '.' n))
                  name,
                [] );
          espan = span;
        }
      else if List.length path = 1 then
        (* Dot-shorthand variant: qualify with the enum type name from
           the expected type when it is known. *)
        let enum_name =
          match ty with
          | Some { Ast.tdesc = Ast.Ty_name [ id ]; _ } -> Some id.Ast.name
          | Some { Ast.tdesc = Ast.Ty_union members; _ } ->
              List.find_map
                (function
                  | { Ast.tdesc = Ast.Ty_name [ id ]; _ } -> Some id.Ast.name
                  | _ -> None)
                members
          | Some
              {
                Ast.tdesc =
                  Ast.Ty_optional { Ast.tdesc = Ast.Ty_name [ id ]; _ };
                _;
              } ->
              Some id.Ast.name
          | _ -> None
        in
        match enum_name with
        | Some e when e <> last -> name_expr [ e; last ]
        | _ -> name_expr path
      else name_expr path
  | VRecord (name, fields) ->
      let field_ty fname =
        let from_fields fs =
          List.find_map
            (fun (f : Ast.field) ->
              if f.Ast.fname.Ast.name = fname then Some f.Ast.fty else None)
            fs
        in
        match ty with
        | Some { Ast.tdesc = Ast.Ty_record fs; _ } -> from_fields fs
        | _ -> (
            match name with
            | Some n -> (
                let last =
                  match List.rev (String.split_on_char '.' n) with
                  | x :: _ -> x
                  | [] -> n
                in
                match List.assoc_opt last st.structs with
                | Some fs -> from_fields fs
                | None -> None)
            | None -> None)
      in
      {
        Ast.edesc =
          Ast.Expr_record
            ( Option.map
                (fun n ->
                  List.map (fun p -> ident p span) (String.split_on_char '.' n))
                name,
              List.map
                (fun (fname, fv) ->
                  (ident fname span, expr_of_value st span (field_ty fname) fv))
                fields );
        espan = span;
      }

(* ---- transformation ---- *)

type subst = (string * Ast.ty) list
type locals = (string * Ast.ty) list

(* Substitute the instantiation's type arguments into a written
   type, keeping its written form: [collections.List(T)] under
   [T := i32] becomes [collections.List(i32)], not the mangled
   instantiation name the full type transform produces. Local type
   tracking keeps written forms for reassignment shorthand, but the
   type parameters in them must not survive into method inference,
   where [List(T)] would bind the method's [T] to the outer
   template's unsubstituted [T]. *)
let rec subst_written_ty (subst : subst) (ty : Ast.ty) : Ast.ty =
  let mk desc = { Ast.tdesc = desc; tspan = ty.tspan } in
  let go = subst_written_ty subst in
  match ty.tdesc with
  | Ast.Ty_name [ id ] -> (
      match List.assoc_opt id.name subst with Some arg -> arg | None -> ty)
  | Ast.Ty_name _ | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null
  | Ast.Ty_invalid ->
      ty
  | Ast.Ty_optional t -> mk (Ast.Ty_optional (go t))
  | Ast.Ty_pointer t -> mk (Ast.Ty_pointer (go t))
  | Ast.Ty_many_pointer t -> mk (Ast.Ty_many_pointer (go t))
  | Ast.Ty_sentinel_pointer (sentinel, t) ->
      mk (Ast.Ty_sentinel_pointer (sentinel, go t))
  | Ast.Ty_slice (is_const, t) -> mk (Ast.Ty_slice (is_const, go t))
  | Ast.Ty_array (len, t) -> mk (Ast.Ty_array (len, go t))
  | Ast.Ty_tuple ts -> mk (Ast.Ty_tuple (List.map go ts))
  | Ast.Ty_record fields ->
      mk
        (Ast.Ty_record
           (List.map
              (fun (f : Ast.field) -> { f with Ast.fty = go f.fty })
              fields))
  | Ast.Ty_fn sig_ ->
      mk
        (Ast.Ty_fn
           {
             sig_ with
             Ast.params =
               List.map
                 (fun (p : Ast.param) ->
                   { p with Ast.pty = Option.map go p.pty })
                 sig_.params;
             ret = Option.map go sig_.ret;
           })
  | Ast.Ty_union ts -> mk (Ast.Ty_union (List.map go ts))
  | Ast.Ty_applied (path, args) -> mk (Ast.Ty_applied (path, List.map go args))

type ops = {
  ty : state -> int -> subst -> Ast.ty -> Ast.ty;
  field : state -> int -> subst -> Ast.field -> Ast.field;
  sig_ : state -> int -> subst -> Ast.fn_sig -> Ast.fn_sig;
  pattern : state -> int -> subst -> Ast.pattern -> Ast.pattern;
  expr : state -> int -> subst -> locals -> Ast.expr -> Ast.expr;
  expr_expected :
    state -> int -> subst -> locals -> Ast.ty option -> Ast.expr -> Ast.expr;
  block : state -> int -> subst -> locals -> Ast.block -> Ast.block;
  block_expected :
    state -> int -> subst -> locals -> Ast.ty option -> Ast.block -> Ast.block;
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
  receiver_ty : state -> subst -> locals -> Ast.expr -> Ast.ty option;
  layout : state -> Ast.ty -> (int * int) option;
  type_arg : state -> int -> subst -> Ast.expr -> Ast.ty option;
}

let template_of st name =
  List.find_opt
    (fun t -> t.tname = name && t.tmodule = st.current_module)
    st.templates

let template_of_key st key = List.find_opt (fun t -> t.tkey = key) st.templates

let template_of_path st names =
  match names with
  | [ name ] -> (
      match template_of st name with
      | Some _ as t -> t
      | None -> (
          match List.assoc_opt [ name ] st.imported_paths with
          | Some _ as t -> t
          | None -> (
              match st.env with
              | Some t -> (
                  match t.tmodule with
                  | Some canonical ->
                      template_of_key st (canonical ^ "\x00" ^ name)
                  | None -> None)
              | None -> None)))
  | head :: rest -> (
      let by_key canonical =
        match rest with
        | [ name ] -> (
            match template_of_key st (canonical ^ "\x00" ^ name) with
            | Some _ as t -> t
            | None ->
                (* Re-exported from an implementation module of the
                   package: defining module is [canonical/src/...]. *)
                List.find_opt
                  (fun t ->
                    t.tname = name
                    && (t.tvis = Ast.Pub || t.tmodule = st.current_module)
                    &&
                    match t.tmodule with
                    | Some m -> String.starts_with ~prefix:(canonical ^ "/") m
                    | None -> false)
                  st.templates)
        | _ -> None
      in
      if String.length head > 0 && head.[0] = '\x00' then
        by_key (String.sub head 1 (String.length head - 1))
      else
        (* Exact visible access path (direct or re-exported). A path
           that merely resolves through an alias to a private template
           is not returned, so the checker reports it as private. *)
        match List.assoc_opt names st.imported_paths with
        | Some _ as t -> t
        | None -> (
            match st.env with
            | Some t -> (
                match List.assoc_opt head t.tenv_imports with
                | Some canonical -> by_key canonical
                | None -> None)
            | None -> None))
  | [] -> None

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

(* [@name_of] operand handling during generic expansion. The operand is
   unevaluated: template declarations and generic type instantiations,
   which have no value form for the checker to resolve, fold to the
   written last identifier here after the instantiation is validated.
   Ordinary calls are left untouched so the checker rejects them as
   calls instead of instantiating them. *)
let transform_name_of ops st depth subst locals (e : Ast.expr) args =
  let literal name =
    {
      Ast.edesc =
        Ast.Expr_literal
          {
            Ast.lkind = Ast.Lit_string;
            ltext = "\"" ^ name ^ "\"";
            lspan = e.espan;
          };
      espan = e.espan;
    }
  in
  let last names = match List.rev names with n :: _ -> n | [] -> "" in
  let rec path_of (x : Ast.expr) =
    match x.Ast.edesc with
    | Ast.Expr_name path -> Some (List.map (fun i -> i.Ast.name) path)
    | Ast.Expr_field (recv, field) ->
        Option.map (fun p -> p @ [ field.Ast.name ]) (path_of recv)
    | _ -> None
  in
  let template_path path =
    match path with
    | head :: _ when List.mem_assoc head locals -> None
    | _ -> template_of_path st path
  in
  let base_name name =
    match String.index_opt name '$' with
    | Some i -> String.sub name 0 i
    | None -> name
  in
  let rec ty_base (ty : Ast.ty) =
    match ty.Ast.tdesc with
    | Ast.Ty_name path | Ast.Ty_applied (path, _) ->
        Some (base_name (last (List.map (fun i -> i.Ast.name) path)))
    | Ast.Ty_pointer inner | Ast.Ty_many_pointer inner -> ty_base inner
    | Ast.Ty_slice _ -> Some "slice"
    | Ast.Ty_array _ -> Some "array"
    | _ -> None
  in
  let generic_method recv (method_id : Ast.ident) =
    match ops.receiver_ty st subst locals recv with
    | None -> false
    | Some recv_ty ->
        List.exists
          (fun t ->
            (t.tname = method_id.name
            || String.ends_with ~suffix:("$" ^ method_id.name) t.tname)
            && (not t.tret_type)
            && (t.tvis = Ast.Pub
               || t.tmodule = st.current_module
               ||
               match st.env with
               | Some env_t -> env_t.tmodule = t.tmodule
               | None -> false)
            &&
            match
              List.find_opt
                (fun (p : Ast.param) ->
                  match p.pdesc with
                  | Ast.Param_name id -> id.name = "self"
                  | Ast.Param_pattern _ | Ast.Param_variadic -> false)
                t.tsig.params
            with
            | Some { Ast.pty = Some self_ty; _ } ->
                ty_base self_ty = ty_base recv_ty && ty_base recv_ty <> None
            | _ -> false)
          st.templates
  in
  match args with
  | [ arg ] -> (
      match arg.Ast.edesc with
      | Ast.Expr_call (callee, call_args) -> (
          match path_of callee with
          | Some path -> (
              match template_path path with
              | Some t when t.tret_type ->
                  (match ops.type_args st depth subst t call_args arg.espan with
                  | Some targs ->
                      ignore (ops.instantiate_type st depth t targs arg.espan)
                  | None -> ());
                  Some (literal (last path))
              | _ -> Some e)
          | None -> Some e)
      | Ast.Expr_type { Ast.tdesc = Ast.Ty_applied (path, targs); _ } -> (
          let names = List.map (fun i -> i.Ast.name) path in
          match template_path names with
          | Some t when t.tret_type ->
              ignore
                (ops.instantiate_type st depth t
                   (List.map (ops.ty st depth subst) targs)
                   arg.espan);
              Some (literal (last names))
          | _ -> None)
      | Ast.Expr_name [ id ] when List.mem_assoc id.name subst ->
          Some (literal id.name)
      | Ast.Expr_name _ | Ast.Expr_field _ -> (
          match path_of arg with
          | Some path when template_path path <> None ->
              Some (literal (last path))
          | _ -> (
              match arg.Ast.edesc with
              | Ast.Expr_field (recv, method_id)
                when generic_method recv method_id ->
                  Some (literal method_id.name)
              | _ -> None))
      | _ -> Some e)
  | _ -> None
