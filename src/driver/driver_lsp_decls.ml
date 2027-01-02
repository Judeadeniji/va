open Va_base
module A = Va_syntax.Ast
include Driver_lsp_decl

let path_of_uri = Driver_lsp_pos.path_of_uri
let uri_of_path = Driver_lsp_pos.uri_of_path

let pattern_names (pat : A.pattern) =
  let rec go (pat : A.pattern) =
    match pat.pat_desc with
    | A.Pat_name id -> [ id ]
    | A.Pat_tuple pats -> List.concat_map go pats
    | A.Pat_record (_, fields) ->
        List.concat_map
          (fun (field, sub) ->
            match sub with None -> [ field ] | Some p -> go p)
          fields
    | A.Pat_wildcard | A.Pat_literal _ | A.Pat_range _ | A.Pat_path _
    | A.Pat_type _ | A.Pat_invalid ->
        []
  in
  go pat

let import_literal_of (b : A.binding) =
  match b.binit with
  | Some
      {
        A.edesc =
          A.Expr_intrinsic
            ({ A.name = "import"; _ }, [ { A.edesc = A.Expr_literal lit; _ } ]);
        _;
      } ->
      let text = lit.ltext in
      let n = String.length text in
      if n >= 2 && text.[0] = '"' && text.[n - 1] = '"' then
        Some (String.sub text 1 (n - 2))
      else None
  | _ -> None

(* The receiver type of a method: [self] as the first parameter after
   any type parameters ([fn List(T).push(T: type, self: *List(T), ...)]
   and the plain [fn sum(self: Point)] alike). A [self] later in the
   list is an ordinary parameter: backdrop-first
   [fn read(bd, self: File, buf)] is a plain function, and offering
   [file.read] would complete a call the compiler rejects. *)
let first_value_param (sig_ : A.fn_sig) =
  List.find_opt
    (fun (param : A.param) ->
      match param.pty with
      | Some t -> type_path t <> Some [ "type" ]
      | None -> true)
    sig_.params

let param_type_name (param : A.param) =
  match param.pty with
  | Some t -> (
      match type_path t with
      | Some path -> Some (List.hd (List.rev path))
      | None -> None)
  | None -> None

let self_type (sig_ : A.fn_sig) =
  match first_value_param sig_ with
  | Some ({ A.pdesc = A.Param_name { A.name = "self"; _ }; _ } as param) ->
      param_type_name param
  | Some _ | None -> None

let first_type (sig_ : A.fn_sig) =
  Option.bind (first_value_param sig_) param_type_name

let rec chain_of_expr (e : A.expr) =
  match e.edesc with
  | A.Expr_name ids -> Some (List.map (fun (i : A.ident) -> i.name) ids)
  | A.Expr_field (inner, id) ->
      Option.map (fun chain -> chain @ [ id.name ]) (chain_of_expr inner)
  | _ -> None

(* The callee chain of a call, seeing through a type-function
   instantiation in receiver position: [collections.FixedList(i32).on_buf]
   is the chain [collections; FixedList; on_buf], with the type arguments
   dropped. Without this, a binding initialized from a generic
   constructor has no type hint for member resolution, so definition
   and hover on its methods ([xs.push]) resolve to nothing. Only
   type-shaped arguments are seen through, so an ordinary call
   result used as a receiver ([make().x]) keeps no chain. *)
let rec callee_chain_of_expr (e : A.expr) =
  match e.edesc with
  | A.Expr_field (inner, id) ->
      Option.map (fun chain -> chain @ [ id.name ]) (callee_chain_of_expr inner)
  | A.Expr_call (callee, args)
    when List.for_all
           (fun (arg : A.arg) ->
             match arg.arg_expr.edesc with
             | A.Expr_type _ -> true
             | A.Expr_name _ | A.Expr_field _ ->
                 chain_of_expr arg.arg_expr <> None
             | _ -> false)
           args ->
      callee_chain_of_expr callee
  | _ -> chain_of_expr e

let rec init_hint_of (e : A.expr) =
  match e.edesc with
  | A.Expr_record (Some ids, _) ->
      Some (Init_record (List.map (fun (i : A.ident) -> i.name) ids))
  | A.Expr_call (callee, _) ->
      Option.map (fun chain -> Init_call chain) (callee_chain_of_expr callee)
  | A.Expr_name _ | A.Expr_field _ ->
      Option.map (fun chain -> Init_name chain) (chain_of_expr e)
  | A.Expr_list (first :: _) | A.Expr_vec (_, first :: _) ->
      Option.map (fun hint -> Init_list hint) (init_hint_of first)
  | A.Expr_unwrap_optional inner | A.Expr_propagate inner -> init_hint_of inner
  | A.Expr_unary (_, inner) -> init_hint_of inner
  | _ -> None

(* A type-value binding ([const Ints = collections.List(i32)]) has no
   HIR binding type to enrich from: the typechecker turns it into a
   type alias. Its detail spells the initializer, which is the type
   it names. Only type-shaped initializers qualify, so an ordinary
   capitalized value binding keeps its inferred type instead. *)
let type_value_init (b : A.binding) (id : A.ident) =
  let capitalized name =
    String.length name > 0 && name.[0] >= 'A' && name.[0] <= 'Z'
  in
  if not (capitalized id.name) then None
  else
    match b.binit with
    | Some ({ A.edesc = A.Expr_type ty; _ } as init) ->
        ignore init;
        Some (render_ty ty)
    | Some { A.edesc = A.Expr_call (callee, args); _ }
      when args <> []
           && List.for_all
                (fun (arg : A.arg) ->
                  match arg.arg_expr.edesc with
                  | A.Expr_type _ -> true
                  | A.Expr_name _ | A.Expr_field _ ->
                      chain_of_expr arg.arg_expr <> None
                  | _ -> false)
                args -> (
        match chain_of_expr callee with
        | Some chain ->
            Some
              (String.concat "." chain ^ "("
              ^ String.concat ", "
                  (List.map
                     (fun (arg : A.arg) ->
                       match arg.arg_expr.edesc with
                       | A.Expr_type ty -> render_ty ty
                       | _ -> (
                           match chain_of_expr arg.arg_expr with
                           | Some chain -> String.concat "." chain
                           | None -> "_"))
                     args)
              ^ ")")
        | None -> None)
    | Some init -> (
        match chain_of_expr init with
        | Some chain
          when match List.rev chain with
               | last :: _ -> capitalized last
               | [] -> false ->
            Some (String.concat "." chain)
        | _ -> None)
    | None -> None

let binding_decls ~uri ~full ~doc (b : A.binding) =
  let kind_word, kind =
    match b.bkind with
    | A.Bind_const -> ("const", KConst)
    | A.Bind_comptime_const -> ("comptime const", KConst)
    | A.Bind_var -> ("var", KVar)
  in
  let import = import_literal_of b in
  List.map
    (fun (id : A.ident) ->
      match import with
      | Some literal ->
          make ~uri ~kind:KModule ~name:id.name ~span:id.nspan ~full
            ~detail:("const " ^ id.name ^ " = @import(\"" ^ literal ^ "\")")
            ~doc ~pub:(is_pub b.bvis) ~pkg:(is_pkg b.bvis) ~import:literal ()
      | None ->
          (* A closure binding carries its return type, so a call
             through it can be typed. An unannotated binding carries
             an initializer hint instead. Tuple patterns get neither:
             one hint cannot describe every element. *)
          let closure_ret, closure_params, closure_param_spans =
            match b.binit with
            | Some { A.edesc = A.Expr_closure (sig_, _); _ } ->
                ( Option.bind sig_.ret type_path,
                  List.map render_param sig_.params,
                  List.filter_map
                    (fun (param : A.param) ->
                      match param.pdesc with
                      | A.Param_name pid ->
                          Some (pid.name, pid.nspan, render_param param)
                      | A.Param_pattern _ | A.Param_variadic -> None)
                    sig_.params )
            | _ -> (None, [], [])
          in
          let single =
            match b.bpattern.pat_desc with A.Pat_name _ -> true | _ -> false
          in
          make ~uri ~kind ~name:id.name ~span:id.nspan ~full
            ~detail:
              (match (b.bpattern.pat_desc, b.bty) with
              | A.Pat_name _, Some t ->
                  kind_word ^ " " ^ id.name ^ ": " ^ render_ty t
              | A.Pat_name _, None -> (
                  match type_value_init b id with
                  | Some rendered ->
                      kind_word ^ " " ^ id.name ^ " = " ^ rendered
                  | None -> kind_word ^ " " ^ id.name)
              | _ -> kind_word ^ " " ^ id.name)
            ~doc ~pub:(is_pub b.bvis) ~pkg:(is_pkg b.bvis)
            ~annotated:(b.bty <> None) ~params:closure_params
            ~param_spans:closure_param_spans
            ?ty:
              (match Option.bind b.bty type_path with
              | Some _ as annotated -> annotated
              | None -> if single then closure_ret else None)
            ?init:
              (if single && b.bty = None then Option.bind b.binit init_hint_of
               else None)
            ?init_span:
              (match b.binit with
              | Some { A.edesc = A.Expr_closure _; _ } -> None
              | Some init -> Some init.espan
              | None -> None)
            ())
    (pattern_names b.bpattern)

let param_spans (sig_ : A.fn_sig) =
  List.filter_map
    (fun (param : A.param) ->
      match param.pdesc with
      | A.Param_name id -> Some (id.name, id.nspan, render_param param)
      | A.Param_pattern _ | A.Param_variadic -> None)
    sig_.params

(* A type function such as [collections.List] returns a struct type
   literal; its fields are the fields of every value of that type, so
   they ride along as children of the function declaration. *)
let type_fn_children ~uri ~parent (fbody : A.block option) =
  let fields_of_expr (e : A.expr) =
    match e.edesc with
    | A.Expr_type { A.tdesc = A.Ty_record fields; _ } -> fields
    | _ -> []
  in
  match fbody with
  | None -> []
  | Some block ->
      List.concat_map
        (fun (stmt : A.stmt) ->
          match stmt.sdesc with
          | A.Stmt_return (Some e) ->
              List.map
                (Driver_lsp_variant.field_decl ~uri ~parent_pub:true ~parent)
                (fields_of_expr e)
          | _ -> [])
        block.bstmts

(* Content-addressed memo for declaration extraction. Hover,
   completion, semantic tokens, and workspace symbols each asked for
   the declarations or locals of the same unchanged text, and every
   ask re-parsed the file; resolving one standard library member
   re-parsed the package and every module it re-exports from. The
   key is the target, the uri stamped into each declaration, and a
   digest of the exact text, so a hit is never stale and no
   invalidation event can be missed. Declaration records are
   immutable and callers copy before changing a field, so sharing
   one list between requests is safe. Both tables are bounded and
   evict least recently used entries, so a long session opening many
   files cannot grow them without limit; very large texts are not
   cached at all. *)
let decl_cache_cap = 256
let decl_cache_max_bytes = 1_000_000

type decl_cache = {
  table : (Va_base.Target.t * string * string, decl list) Hashtbl.t;
  order : (Va_base.Target.t * string * string) list ref;
}

let make_decl_cache () = { table = Hashtbl.create 64; order = ref [] }
let declarations_cache = make_decl_cache ()
let locals_cache = make_decl_cache ()

let cached_decls cache ~uri target text compute =
  if String.length text > decl_cache_max_bytes then compute ~uri target text
  else
    let key = (target, uri, Digest.to_hex (Digest.string text)) in
    match Hashtbl.find_opt cache.table key with
    | Some decls ->
        cache.order := key :: List.filter (fun k -> k <> key) !(cache.order);
        decls
    | None ->
        let decls = compute ~uri target text in
        Hashtbl.replace cache.table key decls;
        cache.order := key :: !(cache.order);
        let rec evict order =
          if Hashtbl.length cache.table <= decl_cache_cap then order
          else
            match List.rev order with
            | [] -> order
            | oldest :: rest_rev ->
                Hashtbl.remove cache.table oldest;
                evict (List.rev rest_rev)
        in
        cache.order := evict !(cache.order);
        decls

(* Finisher names written in #[must_consume(using = [...])], in
   declaration order. Malformed attributes yield no names here; the
   compiler diagnostic is the authority on the shape. *)
let must_consume_finishers (item : A.item) =
  List.concat_map
    (fun (attr : A.attribute) ->
      if attr.aname.name <> "must_consume" then []
      else
        match (attr.aargs, attr.anamed) with
        | [], [ (key, value) ] when key.name = "using" -> (
            match value.edesc with
            | A.Expr_list elems ->
                List.filter_map
                  (fun (e : A.expr) ->
                    match e.edesc with
                    | A.Expr_name [ id ] -> Some id.name
                    | _ -> None)
                  elems
            | _ -> [])
        | _ -> [])
    item.iattrs

let declarations_uncached ~uri target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  List.concat_map
    (fun (index, item) ->
      let docs =
        if index = 0 then snd (split_module_doc text item) else item.idocs
      in
      let doc = clean_doc docs in
      match item.idesc with
      | A.Item_fn f ->
          let params = List.map render_param f.fsig.params in
          let detail =
            Printf.sprintf "fn %s(%s)%s"
              (match f.fowner with
              | Some owner ->
                  A.ty_display f.fowner_binders owner ^ "." ^ f.fname.name
              | None -> f.fname.name)
              (String.concat ", " params)
              (match f.fsig.ret with
              | Some t -> ": " ^ render_ty t
              | None -> "")
          in
          let children = type_fn_children ~uri ~parent:f.fname.name f.fbody in
          let hover =
            match children with
            | [] -> ""
            | fields ->
                detail ^ "\n// fields: "
                ^ String.concat ", "
                    (List.map (fun field -> field.ddetail) fields)
          in
          [
            make ~uri ~kind:KFn ~name:f.fname.name ~span:f.fname.nspan
              ~full:item.ispan ~detail ~hover ~doc ~pub:(is_pub f.fvis)
              ~pkg:(is_pkg f.fvis) ~annotated:(f.fsig.ret <> None) ~params
              ~children ~param_spans:(param_spans f.fsig)
              ?ty:(Option.bind f.fsig.ret type_path)
              ?self:(self_type f.fsig) ?first:(first_type f.fsig)
              ?method_:
                (match f.fowner with
                | Some _ -> Some f.fname.name
                | None -> None)
              ?parent:(A.owner_base_name f.fowner)
              ~must_consume:(must_consume_finishers item)
              ();
          ]
      | A.Item_struct s ->
          let pub = is_pub s.svis in
          let hover =
            let shown, rest =
              let rec take n = function
                | [] -> ([], [])
                | x :: xs ->
                    if n <= 0 then ([], x :: xs)
                    else
                      let shown, rest = take (n - 1) xs in
                      (x :: shown, rest)
              in
              take 12 s.sfields
            in
            (if pub then "pub " else "")
            ^ "struct " ^ s.sname.name ^ " {\n"
            ^ String.concat ""
                (List.map
                   (fun (f : A.field) ->
                     "    "
                     ^ (if is_pub f.fvis then "pub " else "")
                     ^ f.fname.name
                     ^ (if f.foptional then "?" else "")
                     ^ ": " ^ render_ty f.fty ^ ",\n")
                   shown)
            ^ (match rest with
              | [] -> ""
              | _ ->
                  "    // ... "
                  ^ string_of_int (List.length rest)
                  ^ " more fields\n")
            ^ "}"
          in
          [
            make ~uri ~kind:KStruct ~name:s.sname.name ~span:s.sname.nspan
              ~full:item.ispan ~detail:("struct " ^ s.sname.name) ~hover ~doc
              ~pub ~pkg:(is_pkg s.svis)
              ~children:
                (List.map
                   (Driver_lsp_variant.field_decl ~uri ~parent_pub:pub
                      ~parent:s.sname.name)
                   s.sfields)
              ~must_consume:(must_consume_finishers item)
              ();
          ]
      | A.Item_enum e ->
          [
            Driver_lsp_variant.enum_decl ~uri ~doc ~full:item.ispan
              ~name:e.ename ~vis:e.evis ~backing:e.ebacking ~error:e.eerror
              ~variants:e.evariants
              ~must_consume:(must_consume_finishers item)
              ();
          ]
      | A.Item_type_alias a ->
          [
            make ~uri ~kind:KType ~name:a.tname.name ~span:a.tname.nspan
              ~full:item.ispan
              ~detail:("type " ^ a.tname.name ^ " = " ^ render_ty a.tty)
              ~doc ~pub:(is_pub a.tvis) ~pkg:(is_pkg a.tvis)
              ?ty:(type_path a.tty) ();
          ]
      | A.Item_binding b -> binding_decls ~uri ~full:item.ispan ~doc b
      | A.Item_test t ->
          let written =
            let raw = t.test_name.ltext in
            let n = String.length raw in
            if n >= 2 && raw.[0] = '"' then String.sub raw 1 (n - 2) else raw
          in
          (* test "" is legal, but an empty declaration name breaks
             document symbols (VS Code rejects a falsy name) and
             completion labels, so the outline names it plainly. *)
          let name =
            if written = "" then
              if t.test_bench then "(unnamed bench)" else "(unnamed test)"
            else written
          in
          [
            make ~uri ~kind:KTest ~name ~span:t.test_name.lspan ~full:item.ispan
              ~detail:
                ((if t.test_bench then "bench " else "test ")
                ^ if written = "" then "\"\"" else written)
              ~doc ();
          ]
      | A.Item_comptime _ | A.Item_invalid -> [])
    (List.mapi (fun index item -> (index, item)) file.fitems)
  |> fun decls ->
  (* A method listed in its type's #[must_consume(using = [...])]
     carries that fact, so hover and completion can name it a
     finisher without re-reading the attribute. *)
  List.map
    (fun decl ->
      match
        List.find_opt
          (fun type_decl ->
            type_decl.dmust_consume <> []
            && List.mem decl.dname type_decl.dmust_consume
            && (decl.dparent = Some type_decl.dname
               || decl.dself = Some type_decl.dname
               || decl.dfirst = Some type_decl.dname))
          decls
      with
      | Some type_decl when decl.dkind = KFn ->
          { decl with dfinisher_for = Some type_decl.dname }
      | _ -> decl)
    decls

let declarations ?(uri = "") target text =
  cached_decls declarations_cache ~uri target text declarations_uncached

let import_bindings target text =
  declarations target text
  |> List.filter_map (fun d ->
      match d.dimport with
      | Some literal -> Some (d.dname, literal, d.dspan)
      | None -> None)

(* Parameters and local bindings. The walk is deliberately shallow about
   scope: every binding in the item is listed, and [dfull] bounds later
   rename and reference searches to that item. *)
let locals_uncached ~uri target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let param_decls ~full (sig_ : A.fn_sig) =
    List.concat_map
      (fun (p : A.param) ->
        match p.pdesc with
        | A.Param_name id ->
            [
              make ~uri ~kind:KParam ~name:id.name ~span:id.nspan ~full
                ~detail:(render_param p) ~annotated:(p.pty <> None)
                ?ty:(Option.bind p.pty type_path)
                ();
            ]
        | A.Param_pattern pat ->
            List.map
              (fun (id : A.ident) ->
                make ~uri ~kind:KParam ~name:id.name ~span:id.nspan ~full
                  ~detail:id.name ())
              (pattern_names pat)
        | A.Param_variadic -> [])
      sig_.params
  in
  let rec expr_locals ~full (e : A.expr) =
    match e.edesc with
    | A.Expr_literal _ | A.Expr_null | A.Expr_name _ | A.Expr_dot_shorthand _
    | A.Expr_type _ | A.Expr_unreachable | A.Expr_invalid ->
        []
    | A.Expr_unary (_, inner)
    | A.Expr_propagate inner
    | A.Expr_unwrap_optional inner ->
        expr_locals ~full inner
    | A.Expr_binary (_, a, b) -> expr_locals ~full a @ expr_locals ~full b
    | A.Expr_range (a, b, _) ->
        Option.fold ~none:[] ~some:(expr_locals ~full) a
        @ Option.fold ~none:[] ~some:(expr_locals ~full) b
    | A.Expr_call (callee, args) ->
        expr_locals ~full callee
        @ List.concat_map (fun (a : A.arg) -> expr_locals ~full a.arg_expr) args
    | A.Expr_field (inner, _) | A.Expr_tuple_index (inner, _) ->
        expr_locals ~full inner
    | A.Expr_index (a, b) -> expr_locals ~full a @ expr_locals ~full b
    | A.Expr_slice (a, lo, hi, _) ->
        expr_locals ~full a
        @ Option.fold ~none:[] ~some:(expr_locals ~full) lo
        @ Option.fold ~none:[] ~some:(expr_locals ~full) hi
    | A.Expr_list elems | A.Expr_vec (_, elems) ->
        List.concat_map (expr_locals ~full) elems
    | A.Expr_record (_, fields) ->
        List.concat_map (fun (_, v) -> expr_locals ~full v) fields
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_locals ~full block
    | A.Expr_if if_ -> (
        expr_locals ~full if_.if_cond
        @ capture_locals ~full if_.if_capture
        @ block_locals ~full if_.if_then
        @
        match if_.if_else with
        | None -> []
        | Some (A.Else_block block) -> block_locals ~full block
        | Some (A.Else_if inner) -> expr_locals ~full inner)
    | A.Expr_switch (scrutinee, arms) ->
        expr_locals ~full scrutinee
        @ List.concat_map
            (fun (arm : A.arm) ->
              (* The pattern binding, the payload bindings after the
                 arrow, and the guard all introduce names the arm
                 body can use. *)
              (match arm.arm_pat with
                | Some pat ->
                    List.map
                      (fun (id : A.ident) ->
                        make ~uri ~kind:KVar ~name:id.name ~span:id.nspan ~full
                          ~detail:id.name ())
                      (pattern_names pat)
                | None -> [])
              @ List.map
                  (fun (id : A.ident) ->
                    make ~uri ~kind:KVar ~name:id.name ~span:id.nspan ~full
                      ~detail:id.name ())
                  arm.arm_payload
              @ Option.fold ~none:[] ~some:(expr_locals ~full) arm.arm_guard
              @ block_locals ~full arm.arm_body)
            arms
    | A.Expr_while (_, cond, capture, body) ->
        expr_locals ~full cond
        @ capture_locals ~full capture
        @ block_locals ~full body
    | A.Expr_closure (sig_, body) ->
        param_decls ~full sig_
        @ capture_locals ~full sig_.capture
        @ block_locals ~full body
    | A.Expr_intrinsic (_, args) -> List.concat_map (expr_locals ~full) args
    | A.Expr_asm (_, operands) ->
        List.concat_map (fun (v, _) -> expr_locals ~full v) operands
  and capture_locals ~full = function
    | None -> []
    | Some (id : A.ident) ->
        [
          make ~uri ~kind:KVar ~name:id.name ~span:id.nspan ~full
            ~detail:id.name ();
        ]
  and block_locals ~full (block : A.block) =
    List.concat_map (stmt_locals ~full) block.bstmts
  and stmt_locals ~full (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> (
        (* A nested function bounds its own locals. A binding statement
           does not: its name lives in the enclosing item. *)
        match item.idesc with
        | A.Item_binding _ -> item_locals ~full item
        | _ -> item_locals ~full:item.ispan item)
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> expr_locals ~full e
    | A.Stmt_assign (_, _, e) -> expr_locals ~full e
    | A.Stmt_return e | A.Stmt_break (_, e) ->
        Option.fold ~none:[] ~some:(expr_locals ~full) e
    | A.Stmt_continue _ | A.Stmt_invalid -> []
    | A.Stmt_for (_, pat, iterable, body) ->
        List.map
          (fun (id : A.ident) ->
            make ~uri ~kind:KVar ~name:id.name ~span:id.nspan ~full
              ~detail:id.name ~init_span:iterable.espan ())
          (pattern_names pat)
        @ expr_locals ~full iterable @ block_locals ~full body
  and item_locals ~full (item : A.item) =
    match item.idesc with
    | A.Item_fn f ->
        List.map
          (fun (id : A.ident) ->
            make ~uri ~kind:KParam ~name:id.name ~span:id.nspan ~full
              ~detail:(id.name ^ ": type") ~annotated:true ())
          f.fowner_binders
        @ param_decls ~full f.fsig
        @ Option.fold ~none:[] ~some:(block_locals ~full) f.fbody
    | A.Item_binding b ->
        binding_decls ~uri ~full ~doc:"" b
        @ Option.fold ~none:[] ~some:(expr_locals ~full) b.binit
    | A.Item_test t -> block_locals ~full t.test_body
    | A.Item_comptime (_, e) -> expr_locals ~full e
    | A.Item_struct _ | A.Item_enum _ | A.Item_type_alias _ | A.Item_invalid ->
        []
  in
  List.concat_map
    (fun (item : A.item) -> item_locals ~full:item.ispan item)
    file.fitems

let locals ?(uri = "") target text =
  cached_decls locals_cache ~uri target text locals_uncached

(* Drop a closed document's cached declarations and locals. Entries
   are content-keyed and bounded either way; forgetting returns the
   memory sooner and keeps the cap for documents still open. *)
let forget_uri uri =
  let drop cache =
    cache.order :=
      List.filter
        (fun ((_, entry_uri, _) as key) ->
          if entry_uri = uri then (
            Hashtbl.remove cache.table key;
            false)
          else true)
        !(cache.order)
  in
  drop declarations_cache;
  drop locals_cache
