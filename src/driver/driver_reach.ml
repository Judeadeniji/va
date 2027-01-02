module Ast = Va_syntax.Ast

type roots = Check | Build
type demand = All | Names of string list

type plan = {
  file : Ast.file;
  import_demands : (string * demand) list;
  kept_bodies : int;
  total_bodies : int;
}

let demand_key = function
  | All -> "*"
  | Names names -> String.concat "\x00" (List.sort_uniq compare names)

let demand_covers have want =
  match (have, want) with
  | All, _ -> true
  | _, All -> false
  | Names have, Names want -> List.for_all (fun name -> List.mem name have) want

let demand_union a b =
  match (a, b) with
  | All, _ | _, All -> All
  | Names a, Names b -> Names (List.sort_uniq compare (a @ b))

(* Names the compiler may reference without them appearing in kept
   source: cleanup/must-consume handling, vtable construction for the
   concrete-to-interface coercions, and synchronized validation. *)
let implicit_names =
  [
    "deinit";
    "close";
    "drop";
    "allocator";
    "reader";
    "writer";
    "raw_node";
    "share";
  ]

let uniq = List.sort_uniq compare

(* --- identifier collection (over-approximate by design) --- *)

let rec ty_names (ty : Ast.ty) acc =
  match ty.Ast.tdesc with
  | Ast.Ty_name path | Ast.Ty_applied (path, _) -> (
      let acc = List.fold_left (fun acc id -> id.Ast.name :: acc) acc path in
      match ty.Ast.tdesc with
      | Ast.Ty_applied (_, args) ->
          List.fold_left (fun acc t -> ty_names t acc) acc args
      | _ -> acc)
  | Ast.Ty_optional t
  | Ast.Ty_pointer t
  | Ast.Ty_many_pointer t
  | Ast.Ty_slice (_, t) ->
      ty_names t acc
  | Ast.Ty_sentinel_pointer (sentinel, t) ->
      let acc =
        match sentinel with Some e -> expr_names e acc | None -> acc
      in
      ty_names t acc
  | Ast.Ty_array (size, t) -> ty_names t (expr_names size acc)
  | Ast.Ty_tuple ts | Ast.Ty_union ts ->
      List.fold_left (fun acc t -> ty_names t acc) acc ts
  | Ast.Ty_record fields ->
      List.fold_left
        (fun acc (f : Ast.field) ->
          f.Ast.fname.Ast.name :: ty_names f.Ast.fty acc)
        acc fields
  | Ast.Ty_fn sig_ -> sig_names sig_ acc
  | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid -> acc

and sig_names (sig_ : Ast.fn_sig) acc =
  let acc =
    List.fold_left
      (fun acc (p : Ast.param) ->
        let acc =
          match p.Ast.pdesc with
          | Ast.Param_pattern pat -> pattern_names pat acc
          | Ast.Param_name _ | Ast.Param_variadic -> acc
        in
        match p.Ast.pty with Some t -> ty_names t acc | None -> acc)
      acc sig_.Ast.params
  in
  match sig_.Ast.ret with Some t -> ty_names t acc | None -> acc

and pattern_names (pat : Ast.pattern) acc =
  match pat.Ast.pat_desc with
  | Ast.Pat_tuple pats ->
      List.fold_left (fun acc p -> pattern_names p acc) acc pats
  | Ast.Pat_record (path, fields) ->
      let acc = List.fold_left (fun acc id -> id.Ast.name :: acc) acc path in
      List.fold_left
        (fun acc (id, sub) ->
          let acc = id.Ast.name :: acc in
          match sub with Some p -> pattern_names p acc | None -> acc)
        acc fields
  | Ast.Pat_range (lo, hi, _) -> expr_names hi (expr_names lo acc)
  | Ast.Pat_path path ->
      List.fold_left (fun acc id -> id.Ast.name :: acc) acc path
  | Ast.Pat_type t -> ty_names t acc
  | Ast.Pat_wildcard | Ast.Pat_name _ | Ast.Pat_literal _ | Ast.Pat_invalid ->
      acc

and expr_names (e : Ast.expr) acc =
  match e.Ast.edesc with
  | Ast.Expr_name path ->
      List.fold_left (fun acc id -> id.Ast.name :: acc) acc path
  | Ast.Expr_dot_shorthand id -> id.Ast.name :: acc
  | Ast.Expr_unary (_, sub)
  | Ast.Expr_propagate sub
  | Ast.Expr_unwrap_optional sub ->
      expr_names sub acc
  | Ast.Expr_binary (_, a, b) -> expr_names b (expr_names a acc)
  | Ast.Expr_range (lo, hi, _) -> (
      let acc = match lo with Some e -> expr_names e acc | None -> acc in
      match hi with Some e -> expr_names e acc | None -> acc)
  | Ast.Expr_call (callee, args) ->
      List.fold_left
        (fun acc (a : Ast.arg) -> expr_names a.Ast.arg_expr acc)
        (expr_names callee acc) args
  | Ast.Expr_field (sub, id) -> id.Ast.name :: expr_names sub acc
  | Ast.Expr_tuple_index (sub, _) | Ast.Expr_index (sub, _) ->
      expr_names sub acc
  | Ast.Expr_slice (sub, lo, hi, _) -> (
      let acc = expr_names sub acc in
      let acc = match lo with Some e -> expr_names e acc | None -> acc in
      match hi with Some e -> expr_names e acc | None -> acc)
  | Ast.Expr_list es -> List.fold_left (fun acc e -> expr_names e acc) acc es
  | Ast.Expr_vec (t, es) ->
      List.fold_left (fun acc e -> expr_names e acc) (ty_names t acc) es
  | Ast.Expr_record (path, fields) ->
      let acc =
        match path with
        | Some path ->
            List.fold_left (fun acc id -> id.Ast.name :: acc) acc path
        | None -> acc
      in
      List.fold_left
        (fun acc (id, e) -> expr_names e (id.Ast.name :: acc))
        acc fields
  | Ast.Expr_block block -> block_names block acc
  | Ast.Expr_if if_ -> (
      let acc = expr_names if_.Ast.if_cond acc in
      let acc = block_names if_.Ast.if_then acc in
      match if_.Ast.if_else with
      | Some (Ast.Else_block b) -> block_names b acc
      | Some (Ast.Else_if e) -> expr_names e acc
      | None -> acc)
  | Ast.Expr_switch (scrutinee, arms) ->
      List.fold_left
        (fun acc (arm : Ast.arm) ->
          let acc =
            match arm.Ast.arm_pat with
            | Some pat -> pattern_names pat acc
            | None -> acc
          in
          let acc =
            match arm.Ast.arm_guard with
            | Some g -> expr_names g acc
            | None -> acc
          in
          block_names arm.Ast.arm_body acc)
        (expr_names scrutinee acc) arms
  | Ast.Expr_while (_, cond, _, body) -> block_names body (expr_names cond acc)
  | Ast.Expr_closure (sig_, body) -> block_names body (sig_names sig_ acc)
  | Ast.Expr_intrinsic (id, args) ->
      List.fold_left (fun acc e -> expr_names e acc) (id.Ast.name :: acc) args
  | Ast.Expr_type t -> ty_names t acc
  | Ast.Expr_unsafe block | Ast.Expr_comptime block -> block_names block acc
  | Ast.Expr_asm (_, operands) ->
      List.fold_left (fun acc (e, _) -> expr_names e acc) acc operands
  | Ast.Expr_literal _ | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_invalid
    ->
      acc

and block_names (block : Ast.block) acc =
  List.fold_left (fun acc stmt -> stmt_names stmt acc) acc block.Ast.bstmts

and stmt_names (stmt : Ast.stmt) acc =
  match stmt.Ast.sdesc with
  | Ast.Stmt_decl item -> item_names item acc
  | Ast.Stmt_expr e | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> expr_names e acc
  | Ast.Stmt_assign (target, _, e) ->
      let acc =
        match target with
        | Ast.Target_expr e -> expr_names e acc
        | Ast.Target_pattern pat -> pattern_names pat acc
      in
      expr_names e acc
  | Ast.Stmt_return e | Ast.Stmt_break (_, e) -> (
      match e with Some e -> expr_names e acc | None -> acc)
  | Ast.Stmt_continue _ | Ast.Stmt_invalid -> acc
  | Ast.Stmt_for (_, pat, iterable, body) ->
      block_names body (expr_names iterable (pattern_names pat acc))

and item_names (item : Ast.item) acc =
  let acc =
    List.fold_left
      (fun acc (attr : Ast.attribute) ->
        (* Named arguments carry references too: the finishers in
           #[must_consume(using = [wait])] must stay reachable when
           the annotated type is demanded, or validation cannot find
           them in the pruned module. *)
        let acc =
          List.fold_left
            (fun acc (key, e) -> expr_names e (key.Ast.name :: acc))
            acc attr.Ast.anamed
        in
        List.fold_left
          (fun acc e -> expr_names e acc)
          (attr.Ast.aname.Ast.name :: acc)
          attr.Ast.aargs)
      acc item.Ast.iattrs
  in
  match item.Ast.idesc with
  | Ast.Item_fn { fowner; fsig; fbody; _ } -> (
      let acc = match fowner with Some t -> ty_names t acc | None -> acc in
      let acc = sig_names fsig acc in
      match fbody with Some b -> block_names b acc | None -> acc)
  | Ast.Item_struct { sfields; _ } ->
      List.fold_left
        (fun acc (f : Ast.field) -> ty_names f.Ast.fty acc)
        acc sfields
  | Ast.Item_enum { ebacking; evariants; _ } ->
      let acc = match ebacking with Some t -> ty_names t acc | None -> acc in
      List.fold_left
        (fun acc (v : Ast.variant) ->
          let acc = v.Ast.vname.Ast.name :: acc in
          let acc =
            List.fold_left
              (fun acc (f : Ast.field) -> ty_names f.Ast.fty acc)
              acc v.Ast.vpayload
          in
          match v.Ast.vdiscriminant with
          | Some e -> expr_names e acc
          | None -> acc)
        acc evariants
  | Ast.Item_type_alias { tty; _ } -> ty_names tty acc
  | Ast.Item_binding binding -> (
      let acc =
        match binding.Ast.bty with Some t -> ty_names t acc | None -> acc
      in
      match binding.Ast.binit with Some e -> expr_names e acc | None -> acc)
  | Ast.Item_test { test_body; _ } -> block_names test_body acc
  | Ast.Item_comptime (_, e) -> expr_names e acc
  | Ast.Item_invalid -> acc

(* --- declarations --- *)

let pattern_decl_names (pat : Ast.pattern) =
  let rec go pat acc =
    match pat.Ast.pat_desc with
    | Ast.Pat_name id -> id.Ast.name :: acc
    | Ast.Pat_tuple pats -> List.fold_left (fun acc p -> go p acc) acc pats
    | Ast.Pat_record (_, fields) ->
        List.fold_left
          (fun acc (_, sub) ->
            match sub with Some p -> go p acc | None -> acc)
          acc fields
    | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
    | Ast.Pat_type _ | Ast.Pat_invalid ->
        acc
  in
  go pat []

let decl_names (item : Ast.item) =
  match item.Ast.idesc with
  | Ast.Item_fn { fname; fowner; _ } -> (
      let base = fname.Ast.name in
      match Ast.owner_base_name fowner with
      | Some owner -> [ base; owner ^ "." ^ base ]
      | None -> [ base ])
  | Ast.Item_struct { sname; _ } -> [ sname.Ast.name ]
  | Ast.Item_enum { ename; _ } -> [ ename.Ast.name ]
  | Ast.Item_type_alias { tname; _ } -> [ tname.Ast.name ]
  | Ast.Item_binding binding -> pattern_decl_names binding.Ast.bpattern
  | Ast.Item_test _ | Ast.Item_comptime _ | Ast.Item_invalid -> []

let is_template (sig_ : Ast.fn_sig) =
  List.exists
    (fun (p : Ast.param) ->
      p.Ast.pcomptime
      ||
      match p.Ast.pty with
      | Some { Ast.tdesc = Ast.Ty_name [ { Ast.name = "type"; _ } ]; _ } -> true
      | _ -> false)
    sig_.Ast.params

let import_binding (item : Ast.item) =
  match item.Ast.idesc with
  | Ast.Item_binding
      {
        Ast.bpattern = { Ast.pat_desc = Ast.Pat_name alias; _ };
        binit =
          Some
            {
              Ast.edesc =
                Ast.Expr_intrinsic
                  ( { Ast.name = "import"; _ },
                    [ { Ast.edesc = Ast.Expr_literal { Ast.ltext; _ }; _ } ] );
              _;
            };
        _;
      } ->
      let literal =
        if
          String.length ltext >= 2
          && ltext.[0] = '"'
          && ltext.[String.length ltext - 1] = '"'
        then String.sub ltext 1 (String.length ltext - 2)
        else ltext
      in
      Some (alias.Ast.name, literal)
  | _ -> None

let visibility_of (item : Ast.item) =
  match item.Ast.idesc with
  | Ast.Item_fn { fvis; _ } -> fvis
  | Ast.Item_struct { svis; _ } -> svis
  | Ast.Item_enum { evis; _ } -> evis
  | Ast.Item_type_alias { tvis; _ } -> tvis
  | Ast.Item_binding binding -> binding.Ast.bvis
  | Ast.Item_test { test_vis; _ } -> test_vis
  | Ast.Item_comptime (vis, _) -> vis
  | Ast.Item_invalid -> Ast.Private

let expand_names names =
  List.concat_map
    (fun name ->
      name
      ::
      (match String.index_opt name '_' with
      | Some i when i + 1 < String.length name ->
          [ String.sub name (i + 1) (String.length name - i - 1) ]
      | _ -> []))
    names

let plan ~roots ~own ~demand ~extra (file : Ast.file) =
  let items = file.Ast.fitems in
  let has_main =
    List.exists
      (fun item ->
        match item.Ast.idesc with
        | Ast.Item_fn { fname = { Ast.name = "main"; _ }; fowner = None; _ } ->
            true
        | _ -> false)
      items
  in
  let demanded_names =
    expand_names
      (match demand with All -> extra | Names names -> names @ extra)
  in
  let is_root_item item =
    match (roots, own, demand) with
    | Check, true, _ -> true
    | _, _, All -> true
    | Build, true, Names _ -> (
        match item.Ast.idesc with
        | Ast.Item_fn { fname = { Ast.name = "main"; _ }; fowner = None; _ } ->
            true
        | Ast.Item_fn { fextern = Some _; fbody = Some _; _ } -> true
        | Ast.Item_binding { Ast.bkind = Ast.Bind_var; _ } -> true
        | Ast.Item_comptime _ -> true
        | _ -> (not has_main) && visibility_of item = Ast.Pub)
    | _ -> false
  in
  (* Type declarations and import bindings are always kept: layouts,
     signatures, and alias resolution are skeleton work. Their
     references join the closure only when the declaration itself is
     demanded or referenced, except import bindings, whose target
     demand is computed separately below. *)
  let kept = Array.make (List.length items) false in
  let items_arr = Array.of_list items in
  let refs = ref (demanded_names @ implicit_names) in
  (* Type re-exports are skeleton: classification (synchronized,
     must-consume, layout) reads them even when user code never
     spells the type name, e.g. a CancelSource obtained from
     with_cancel and captured by a spawn closure. *)
  let type_reexport item =
    match item.Ast.idesc with
    | Ast.Item_binding
        {
          Ast.bpattern = { Ast.pat_desc = Ast.Pat_name name; _ };
          binit =
            Some
              {
                Ast.edesc =
                  ( Ast.Expr_name [ _; { Ast.name = member; _ } ]
                  | Ast.Expr_field
                      ( { Ast.edesc = Ast.Expr_name [ _ ]; _ },
                        { Ast.name = member; _ } ) );
                _;
              };
          _;
        } ->
        String.length name.Ast.name > 0
        && name.Ast.name.[0] >= 'A'
        && name.Ast.name.[0] <= 'Z'
        && member = name.Ast.name
    | _ -> false
  in
  let seed item =
    type_reexport item || is_root_item item
    || List.exists (fun name -> List.mem name demanded_names) (decl_names item)
    ||
    (* Legacy prefixed spelling ([fixed_list_on_buf], [duration_seconds]):
       seed the owner re-export so the defining module loads and the
       diagnostic can name the method form. *)
    List.exists
      (fun decl ->
        let owner = String.lowercase_ascii decl in
        List.exists
          (fun name -> String.starts_with ~prefix:(owner ^ "_") name)
          demanded_names)
      (decl_names item)
  in
  Array.iteri (fun i item -> if seed item then kept.(i) <- true) items_arr;
  (* Closure: referenced names from kept items keep more items, to a
     fixpoint. Always-kept items contribute references only once
     seeded or referenced by name. *)
  let contributed = Array.make (List.length items) false in
  let rec fixpoint () =
    let grew = ref false in
    Array.iteri
      (fun i item ->
        let names = decl_names item in
        let referenced = List.exists (fun name -> List.mem name !refs) names in
        if (not kept.(i)) && referenced then (
          kept.(i) <- true;
          grew := true);
        if kept.(i) && not contributed.(i) then (
          (* Import bindings contribute nothing here: the alias name
             itself must not keep same-named declarations. *)
          if import_binding item = None then refs := item_names item !refs;
          contributed.(i) <- true;
          grew := true))
      items_arr;
    if !grew then fixpoint ()
  in
  fixpoint ();
  (* Type declarations stay for layout, so imports their fields
     reference are demanded even when the type itself is unreached. *)
  let kept_items =
    List.filteri
      (fun i item ->
        kept.(i)
        ||
        match item.Ast.idesc with
        | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _ -> true
        | _ -> false)
      items
  in
  let all_idents =
    uniq (List.fold_left (fun acc item -> item_names item acc) [] kept_items)
  in
  (* Import bindings may be nested in a top-level conditional
     ([if builtin.os == ... { const impl = @import(...) }]). *)
  let nested_imports =
    let rec from_expr kept_flag (e : Ast.expr) acc =
      match e.Ast.edesc with
      | Ast.Expr_block block -> from_block kept_flag block acc
      | Ast.Expr_if if_ -> (
          let acc = from_block kept_flag if_.Ast.if_then acc in
          match if_.Ast.if_else with
          | Some (Ast.Else_block block) -> from_block kept_flag block acc
          | Some (Ast.Else_if e) -> from_expr kept_flag e acc
          | None -> acc)
      | Ast.Expr_comptime block | Ast.Expr_unsafe block ->
          from_block kept_flag block acc
      | _ -> acc
    and from_block kept_flag (block : Ast.block) acc =
      List.fold_left
        (fun acc (stmt : Ast.stmt) ->
          match stmt.Ast.sdesc with
          | Ast.Stmt_decl item -> from_item kept_flag item acc
          | _ -> acc)
        acc block.Ast.bstmts
    and from_item kept_flag (item : Ast.item) acc =
      match import_binding item with
      | Some (alias, literal) -> (alias, literal, kept_flag, item) :: acc
      | None -> (
          match item.Ast.idesc with
          | Ast.Item_comptime (_, e) -> from_expr kept_flag e acc
          | _ -> acc)
    in
    List.fold_left
      (fun acc (i, item) -> from_item kept.(i) item acc)
      []
      (List.mapi (fun i item -> (i, item)) items)
  in
  let import_demands =
    List.map
      (fun (alias, literal, kept_flag, item) ->
        let whole, members = Driver_reach_alias.alias_use alias kept_items in
        (* A kept import binding is a re-exported module: the
               importer reaches through it ([re.helper.answer()]),
               so the names it demanded from this module are the
               demand on the target, even though no member is
               spelled through the alias in this file. *)
        let demand =
          if
            whole
            || roots = Build && own && (not has_main) && kept_flag
               && visibility_of item = Ast.Pub
          then All
          else if members = [] && not kept_flag then Names []
          else
            Names (uniq (expand_names (members @ all_idents @ demanded_names)))
        in
        (literal, demand))
      nested_imports
  in
  let total_bodies = ref 0 in
  let kept_bodies = ref 0 in
  let stub_item i (item : Ast.item) : Ast.item option =
    match item.Ast.idesc with
    | Ast.Item_fn { fbody = Some _; _ } ->
        incr total_bodies;
        if kept.(i) then (
          incr kept_bodies;
          Some item)
        else None
    | Ast.Item_fn _ -> if kept.(i) then Some item else None
    | Ast.Item_binding _ ->
        if kept.(i) || import_binding item <> None then Some item else None
    | Ast.Item_test _ -> if kept.(i) then Some item else None
    | Ast.Item_comptime _ when not kept.(i) ->
        (* Dependency comptime blocks do not run for importers, and
           unreached own comptime under build roots does not run. *)
        None
    | _ -> Some item
  in
  let file =
    {
      file with
      Ast.fitems =
        List.filter_map
          (fun (i, item) -> stub_item i item)
          (List.mapi (fun i item -> (i, item)) items);
    }
  in
  {
    file;
    import_demands;
    kept_bodies = !kept_bodies;
    total_bodies = !total_bodies;
  }
