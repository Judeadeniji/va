open Va_base

type symbol_kind =
  | Local
  | Param
  | Module_fn
  | Module_binding
  | Extern_fn
  | Unsafe_fn
  | Import
  | Builtin_value

type decl_kind =
  | Decl_const
  | Decl_comptime_const
  | Decl_var
  | Decl_param
  | Decl_pattern
  | Decl_other

type symbol = {
  sname : string;
  sty : Hir.ty;
  smutable : bool;
  skind : symbol_kind;
  sdecl : decl_kind;
  svis : Hir.visibility;
  sspan : Span.t;
}

type env = { scopes : symbol list list; module_syms : symbol list }

let empty = { scopes = [ [] ]; module_syms = [] }
let with_module module_syms = { scopes = [ [] ]; module_syms }
let push_scope env = { env with scopes = [] :: env.scopes }

(* Checked-dead declarations shadow module symbols while checked. *)
let shadow_module env syms =
  { scopes = [ [] ]; module_syms = syms @ env.module_syms }

let define env sym =
  match env.scopes with
  | [] -> ({ env with scopes = [ [ sym ] ] }, false)
  | scope :: rest ->
      let dup = List.exists (fun s -> s.sname = sym.sname) scope in
      ({ env with scopes = (sym :: scope) :: rest }, dup)

let lookup env name =
  let rec go = function
    | [] -> List.find_opt (fun s -> s.sname = name) env.module_syms
    | scope :: rest -> (
        match List.find_opt (fun s -> s.sname = name) scope with
        | Some _ as hit -> hit
        | None -> go rest)
  in
  go env.scopes

let lookup_module env name =
  List.find_opt (fun s -> s.sname = name) env.module_syms

let module_symbols env = env.module_syms

let in_scope_names env =
  let names =
    List.concat_map (List.map (fun s -> s.sname)) env.scopes
    @ List.map (fun s -> s.sname) env.module_syms
  in
  List.sort_uniq String.compare names
