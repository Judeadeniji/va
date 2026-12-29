open Va_base
module A = Va_syntax.Ast

let path_of_uri uri =
  if String.starts_with ~prefix:"file://" uri then
    let rest = String.sub uri 7 (String.length uri - 7) in
    (* file:///path and file://host/path both reduce to /path here. *)
    if String.starts_with ~prefix:"/" rest then rest
    else
      match String.index_opt rest '/' with
      | Some i -> String.sub rest i (String.length rest - i)
      | None -> rest
  else uri

let uri_of_path path = "file://" ^ path

let builtin_types =
  [
    "i8";
    "i16";
    "i32";
    "i64";
    "i128";
    "isize";
    "u8";
    "u16";
    "u32";
    "u64";
    "u128";
    "usize";
    "f16";
    "f32";
    "f64";
    "bool";
    "str";
    "void";
    "never";
    "char";
    "error";
  ]

let is_builtin_type name = List.mem name builtin_types

let rec render_ty (t : A.ty) =
  match t.tdesc with
  | A.Ty_name ids -> String.concat "." (List.map (fun i -> i.A.name) ids)
  | A.Ty_error -> "error"
  | A.Ty_optional inner -> "?" ^ render_ty inner
  | A.Ty_pointer inner -> "*" ^ render_ty inner
  | A.Ty_many_pointer inner -> "[*]" ^ render_ty inner
  | A.Ty_sentinel_pointer (_, inner) -> "[*:0]" ^ render_ty inner
  | A.Ty_slice inner -> "[]" ^ render_ty inner
  | A.Ty_array (_, inner) -> "[_] " ^ render_ty inner
  | A.Ty_tuple elems ->
      "(" ^ String.concat ", " (List.map render_ty elems) ^ ")"
  | A.Ty_union members -> String.concat " | " (List.map render_ty members)
  | A.Ty_literal lit -> lit.ltext
  | A.Ty_null -> "null"
  | A.Ty_applied (ids, args) ->
      String.concat "." (List.map (fun i -> i.A.name) ids)
      ^ "("
      ^ String.concat ", " (List.map render_ty args)
      ^ ")"
  | A.Ty_record fields ->
      "{ "
      ^ String.concat ", "
          (List.map
             (fun (f : A.field) -> f.fname.name ^ ": " ^ render_ty f.fty)
             fields)
      ^ " }"
  | A.Ty_fn sig_ -> (
      "fn("
      ^ String.concat ", " (List.map render_param sig_.params)
      ^ ")"
      ^ match sig_.ret with Some t -> ": " ^ render_ty t | None -> "")
  | A.Ty_invalid -> "..."

and render_param (p : A.param) =
  let name =
    match p.pdesc with
    | A.Param_name id -> id.name
    | A.Param_pattern _ -> "_"
    | A.Param_variadic -> "..."
  in
  let prefix = if p.prest then "..." else "" in
  match p.pty with
  | Some t -> prefix ^ name ^ ": " ^ render_ty t
  | None -> prefix ^ name

(* Named type path of an annotation, looking through pointers, optionals,
   and slices: *Point and ?io.Writer still name their type. *)
let rec type_path (t : A.ty) =
  match t.tdesc with
  | A.Ty_name ids -> Some (List.map (fun i -> i.A.name) ids)
  | A.Ty_applied (ids, _) -> Some (List.map (fun i -> i.A.name) ids)
  | A.Ty_optional inner
  | A.Ty_pointer inner
  | A.Ty_many_pointer inner
  | A.Ty_slice inner ->
      type_path inner
  | A.Ty_sentinel_pointer (_, inner) | A.Ty_array (_, inner) -> type_path inner
  | A.Ty_error | A.Ty_tuple _ | A.Ty_union _ | A.Ty_literal _ | A.Ty_null
  | A.Ty_record _ | A.Ty_fn _ | A.Ty_invalid ->
      None

type kind =
  | KFn
  | KStruct
  | KEnum
  | KType
  | KConst
  | KVar
  | KField
  | KVariant
  | KModule
  | KParam
  | KTest

type decl = {
  dname : string;
  dspan : Span.t;
  dfull : Span.t;
  ddetail : string;
  ddoc : string;
  duri : string;
  dkind : kind;
  dpub : bool;
  dparams : string list;
  dchildren : decl list;
  dty : string list option;
  dimport : string option;
  dself : string option;
}

let make ~uri ~kind ~name ~span ~full ~detail ?(doc = "") ?(pub = false)
    ?(params = []) ?(children = []) ?ty ?import ?self () =
  {
    dname = name;
    dspan = span;
    dfull = full;
    ddetail = detail;
    ddoc = doc;
    duri = uri;
    dkind = kind;
    dpub = pub;
    dparams = params;
    dchildren = children;
    dty = ty;
    dimport = import;
    dself = self;
  }

let clean_doc (docs : A.doc list) =
  let strip line =
    let line = String.trim line in
    let drop_prefix prefix s =
      if String.starts_with ~prefix s then
        String.trim
          (String.sub s (String.length prefix)
             (String.length s - String.length prefix))
      else s
    in
    line |> drop_prefix "///" |> drop_prefix "/**" |> drop_prefix "*/"
    |> drop_prefix "*"
  in
  docs
  |> List.concat_map (fun (d : A.doc) -> String.split_on_char '\n' d.dtext)
  |> List.map strip
  |> List.filter (fun l -> l <> "")
  |> String.concat "\n"

let is_pub = function A.Pub | A.Pub_package -> true | A.Private -> false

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

let self_type (sig_ : A.fn_sig) =
  match sig_.params with
  | { A.pdesc = A.Param_name { A.name = "self"; _ }; pty = Some t; _ } :: _ -> (
      match type_path t with
      | Some path -> Some (List.hd (List.rev path))
      | None -> None)
  | _ -> None

let field_decl ~uri ~parent_pub (f : A.field) =
  make ~uri ~kind:KField ~name:f.fname.name ~span:f.fname.nspan ~full:f.fspan
    ~detail:(f.fname.name ^ ": " ^ render_ty f.fty)
    ~doc:(clean_doc f.fdocs)
    ~pub:(parent_pub && is_pub f.fvis)
    ?ty:(type_path f.fty) ()

let variant_decl ~uri ~parent_pub (v : A.variant) =
  let payload =
    match v.vpayload with
    | [] -> ""
    | fields ->
        "("
        ^ String.concat ", "
            (List.map
               (fun (f : A.field) -> f.fname.name ^ ": " ^ render_ty f.fty)
               fields)
        ^ ")"
  in
  make ~uri ~kind:KVariant ~name:v.vname.name ~span:v.vname.nspan ~full:v.vspan
    ~detail:(v.vname.name ^ payload) ~doc:(clean_doc v.vdocs) ~pub:parent_pub
    ~children:(List.map (field_decl ~uri ~parent_pub) v.vpayload)
    ()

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
            ~doc ~pub:(is_pub b.bvis) ~import:literal ()
      | None ->
          make ~uri ~kind ~name:id.name ~span:id.nspan ~full
            ~detail:
              (match (b.bpattern.pat_desc, b.bty) with
              | A.Pat_name _, Some t ->
                  kind_word ^ " " ^ id.name ^ ": " ^ render_ty t
              | _ -> kind_word ^ " " ^ id.name)
            ~doc ~pub:(is_pub b.bvis)
            ?ty:(Option.bind b.bty type_path)
            ())
    (pattern_names b.bpattern)

let declarations ?(uri = "") target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  List.concat_map
    (fun (item : A.item) ->
      let doc = clean_doc item.idocs in
      match item.idesc with
      | A.Item_fn f ->
          let params = List.map render_param f.fsig.params in
          [
            make ~uri ~kind:KFn ~name:f.fname.name ~span:f.fname.nspan
              ~full:item.ispan
              ~detail:
                (Printf.sprintf "fn %s(%s)%s" f.fname.name
                   (String.concat ", " params)
                   (match f.fsig.ret with
                   | Some t -> ": " ^ render_ty t
                   | None -> ""))
              ~doc ~pub:(is_pub f.fvis) ~params
              ?ty:(Option.bind f.fsig.ret type_path)
              ?self:(self_type f.fsig) ();
          ]
      | A.Item_struct s ->
          let pub = is_pub s.svis in
          [
            make ~uri ~kind:KStruct ~name:s.sname.name ~span:s.sname.nspan
              ~full:item.ispan ~detail:("struct " ^ s.sname.name) ~doc ~pub
              ~children:(List.map (field_decl ~uri ~parent_pub:pub) s.sfields)
              ();
          ]
      | A.Item_enum e ->
          let pub = is_pub e.evis in
          [
            make ~uri ~kind:KEnum ~name:e.ename.name ~span:e.ename.nspan
              ~full:item.ispan ~detail:("enum " ^ e.ename.name) ~doc ~pub
              ~children:
                (List.map (variant_decl ~uri ~parent_pub:pub) e.evariants)
              ();
          ]
      | A.Item_type_alias a ->
          [
            make ~uri ~kind:KType ~name:a.tname.name ~span:a.tname.nspan
              ~full:item.ispan
              ~detail:("type " ^ a.tname.name ^ " = " ^ render_ty a.tty)
              ~doc ~pub:(is_pub a.tvis) ?ty:(type_path a.tty) ();
          ]
      | A.Item_binding b -> binding_decls ~uri ~full:item.ispan ~doc b
      | A.Item_test t ->
          let name =
            let raw = t.test_name.ltext in
            let n = String.length raw in
            if n >= 2 && raw.[0] = '"' then String.sub raw 1 (n - 2) else raw
          in
          [
            make ~uri ~kind:KTest ~name ~span:t.test_name.lspan ~full:item.ispan
              ~detail:((if t.test_bench then "bench " else "test ") ^ name)
              ~doc ();
          ]
      | A.Item_comptime _ | A.Item_invalid -> [])
    file.fitems

let import_bindings target text =
  declarations target text
  |> List.filter_map (fun d ->
      match d.dimport with
      | Some literal -> Some (d.dname, literal, d.dspan)
      | None -> None)

(* Parameters and local bindings. The walk is deliberately shallow about
   scope: every binding in the item is listed, and [dfull] bounds later
   rename and reference searches to that item. *)
let locals ?(uri = "") target text =
  let file, _ = Va_syntax.Parser.parse_file_recover target text in
  let param_decls ~full (sig_ : A.fn_sig) =
    List.concat_map
      (fun (p : A.param) ->
        match p.pdesc with
        | A.Param_name id ->
            [
              make ~uri ~kind:KParam ~name:id.name ~span:id.nspan ~full
                ~detail:(render_param p)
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
    | A.Expr_list elems -> List.concat_map (expr_locals ~full) elems
    | A.Expr_record (_, fields) ->
        List.concat_map (fun (_, v) -> expr_locals ~full v) fields
    | A.Expr_block block | A.Expr_unsafe block | A.Expr_comptime block ->
        block_locals ~full block
    | A.Expr_if if_ -> (
        expr_locals ~full if_.if_cond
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
              Option.fold ~none:[] ~some:(expr_locals ~full) arm.arm_guard
              @ block_locals ~full arm.arm_body)
            arms
    | A.Expr_while (_, cond, _, body) ->
        expr_locals ~full cond @ block_locals ~full body
    | A.Expr_closure (sig_, body) ->
        param_decls ~full sig_ @ block_locals ~full body
    | A.Expr_intrinsic (_, args) -> List.concat_map (expr_locals ~full) args
    | A.Expr_asm (_, operands) ->
        List.concat_map (fun (v, _) -> expr_locals ~full v) operands
  and block_locals ~full (block : A.block) =
    List.concat_map (stmt_locals ~full) block.bstmts
  and stmt_locals ~full (stmt : A.stmt) =
    match stmt.sdesc with
    | A.Stmt_decl item -> item_locals ~full item
    | A.Stmt_expr e | A.Stmt_defer e | A.Stmt_errdefer e -> expr_locals ~full e
    | A.Stmt_assign (_, _, e) -> expr_locals ~full e
    | A.Stmt_return e | A.Stmt_break (_, e) ->
        Option.fold ~none:[] ~some:(expr_locals ~full) e
    | A.Stmt_continue _ | A.Stmt_invalid -> []
    | A.Stmt_for (_, pat, iterable, body) ->
        List.map
          (fun (id : A.ident) ->
            make ~uri ~kind:KVar ~name:id.name ~span:id.nspan ~full
              ~detail:id.name ())
          (pattern_names pat)
        @ expr_locals ~full iterable @ block_locals ~full body
  and item_locals ~full (item : A.item) =
    match item.idesc with
    | A.Item_fn f ->
        param_decls ~full f.fsig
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
