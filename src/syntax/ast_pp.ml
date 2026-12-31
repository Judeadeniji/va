(* Canonical S-expression printing. Exhaustive matches on every AST sum
   type: adding a node kind fails compilation here until it is printed. *)

let join = String.concat " "

let paren head parts =
  match parts with
  | [] -> "(" ^ head ^ ")"
  | _ -> "(" ^ head ^ " " ^ join parts ^ ")"

let path ids = String.concat "." (List.map (fun id -> id.Ast.name) ids)
let literal lit = lit.Ast.ltext
let visibility = function Ast.Private -> "private" | Ast.Pub -> "pub"

let rec ty t =
  match t.Ast.tdesc with
  | Ast.Ty_name ids -> paren "ty-name" [ path ids ]
  | Ast.Ty_error -> "(ty-error)"
  | Ast.Ty_optional inner -> paren "ty-optional" [ ty inner ]
  | Ast.Ty_pointer inner -> paren "ty-pointer" [ ty inner ]
  | Ast.Ty_many_pointer inner -> paren "ty-many-pointer" [ ty inner ]
  | Ast.Ty_sentinel_pointer (sentinel, inner) ->
      paren "ty-sentinel-pointer"
        [ (match sentinel with Some e -> expr e | None -> "_"); ty inner ]
  | Ast.Ty_slice (is_const, inner) ->
      paren (if is_const then "ty-slice-const" else "ty-slice") [ ty inner ]
  | Ast.Ty_array (len, inner) -> paren "ty-array" [ expr len; ty inner ]
  | Ast.Ty_tuple elems -> paren "ty-tuple" (List.map ty elems)
  | Ast.Ty_record fields -> paren "ty-record" (List.map field fields)
  | Ast.Ty_fn sig_ -> paren "ty-fn" [ fn_sig sig_ ]
  | Ast.Ty_union members -> paren "ty-union" (List.map ty members)
  | Ast.Ty_literal lit -> paren "ty-literal" [ literal lit ]
  | Ast.Ty_null -> "(ty-null)"
  | Ast.Ty_applied (ids, args) ->
      paren "ty-applied" (path ids :: List.map ty args)
  | Ast.Ty_invalid -> "(ty-invalid)"

and field f =
  paren "field"
    ((f.Ast.fname.Ast.name :: (if f.Ast.foptional then [ "optional" ] else []))
    @ List.map attribute f.Ast.fattrs
    @ [ ty f.Ast.fty ])

and attribute a =
  paren "attr"
    ((a.Ast.aname.Ast.name :: List.map expr a.Ast.aargs)
    @ List.map
        (fun (key, e) -> paren "named" [ key.Ast.name; expr e ])
        a.Ast.anamed)

and param p =
  let head =
    match p.Ast.pdesc with
    | Ast.Param_name id -> id.Ast.name
    | Ast.Param_pattern pat -> pattern pat
    | Ast.Param_variadic -> "..."
  in
  paren "param"
    ((if p.Ast.pcomptime then [ "comptime" ] else [])
    @ (if p.Ast.prest then [ "rest" ] else [])
    @ [ head ]
    @ match p.Ast.pty with Some t -> [ ty t ] | None -> [])

and fn_sig s =
  paren "sig"
    ((match s.Ast.capture with
       | Some id -> [ paren "capture" [ id.Ast.name ] ]
       | None -> [])
    @ List.map param s.Ast.params
    @ [ paren "ret" (match s.Ast.ret with Some t -> [ ty t ] | None -> []) ])

and pattern p =
  match p.Ast.pat_desc with
  | Ast.Pat_wildcard -> "(pat-wildcard)"
  | Ast.Pat_name id -> paren "pat-name" [ id.Ast.name ]
  | Ast.Pat_tuple pats -> paren "pat-tuple" (List.map pattern pats)
  | Ast.Pat_record (ids, fields) ->
      paren "pat-record"
        (path ids
        :: List.map
             (fun (name, sub) ->
               match sub with
               | Some sub -> paren "pat-field" [ name.Ast.name; pattern sub ]
               | None -> name.Ast.name)
             fields)
  | Ast.Pat_literal lit -> paren "pat-literal" [ literal lit ]
  | Ast.Pat_range (lo, hi, inclusive) ->
      paren
        (if inclusive then "pat-range-inclusive" else "pat-range")
        [ expr lo; expr hi ]
  | Ast.Pat_path ids -> paren "pat-path" [ path ids ]
  | Ast.Pat_type t -> paren "pat-type" [ ty t ]
  | Ast.Pat_invalid -> "(pat-invalid)"

and unop = function
  | Ast.Neg -> "-"
  | Ast.Not -> "!"
  | Ast.Bit_not -> "~"
  | Ast.Addr -> "&"
  | Ast.Deref -> "*"

and binop = function
  | Ast.Add -> "+"
  | Ast.Sub -> "-"
  | Ast.Mul -> "*"
  | Ast.Div -> "/"
  | Ast.Rem -> "%"
  | Ast.Add_wrap -> "+%"
  | Ast.Sub_wrap -> "-%"
  | Ast.Mul_wrap -> "*%"
  | Ast.Add_sat -> "+|"
  | Ast.Sub_sat -> "-|"
  | Ast.Mul_sat -> "*|"
  | Ast.Shl -> "<<"
  | Ast.Shr -> ">>"
  | Ast.Bit_and -> "&"
  | Ast.Bit_xor -> "^"
  | Ast.Bit_or -> "|"
  | Ast.Eq -> "=="
  | Ast.Not_eq -> "!="
  | Ast.Lt -> "<"
  | Ast.Le -> "<="
  | Ast.Gt -> ">"
  | Ast.Ge -> ">="
  | Ast.And -> "&&"
  | Ast.Is_type -> "is"
  | Ast.Or -> "||"

and arg a =
  paren "arg"
    ((match a.Ast.arg_name with
       | Some id -> [ paren "name" [ id.Ast.name ] ]
       | None -> [])
    @ (if a.Ast.arg_spread then [ "spread" ] else [])
    @ [ expr a.Ast.arg_expr ])

and expr e =
  match e.Ast.edesc with
  | Ast.Expr_literal lit -> paren "literal" [ literal lit ]
  | Ast.Expr_null -> "(null)"
  | Ast.Expr_name ids -> paren "name" [ path ids ]
  | Ast.Expr_dot_shorthand id -> paren "dot-shorthand" [ id.Ast.name ]
  | Ast.Expr_unary (op, inner) -> paren "unary" [ unop op; expr inner ]
  | Ast.Expr_binary (op, lhs, rhs) ->
      paren "binary" [ binop op; expr lhs; expr rhs ]
  | Ast.Expr_range (lo, hi, inclusive) ->
      paren
        (if inclusive then "range-inclusive" else "range")
        [
          (match lo with Some e -> expr e | None -> "_");
          (match hi with Some e -> expr e | None -> "_");
        ]
  | Ast.Expr_call (callee, args) ->
      paren "call" (expr callee :: List.map arg args)
  | Ast.Expr_field (base, id) -> paren "field" [ expr base; id.Ast.name ]
  | Ast.Expr_tuple_index (base, index) ->
      paren "tuple-index" [ expr base; index ]
  | Ast.Expr_index (base, index) -> paren "index" [ expr base; expr index ]
  | Ast.Expr_slice (base, lo, hi, inclusive) ->
      paren
        (if inclusive then "slice-inclusive" else "slice")
        [
          expr base;
          (match lo with Some e -> expr e | None -> "_");
          (match hi with Some e -> expr e | None -> "_");
        ]
  | Ast.Expr_propagate inner -> paren "propagate" [ expr inner ]
  | Ast.Expr_unwrap_optional inner -> paren "unwrap-optional" [ expr inner ]
  | Ast.Expr_list elems -> paren "list" (List.map expr elems)
  | Ast.Expr_vec (elem_ty, lanes) ->
      paren "vec"
        (ty elem_ty :: string_of_int (List.length lanes) :: List.map expr lanes)
  | Ast.Expr_record (path_opt, fields) ->
      paren "record"
        ((match path_opt with Some ids -> [ path ids ] | None -> [])
        @ List.map
            (fun (name, value) -> paren "field" [ name.Ast.name; expr value ])
            fields)
  | Ast.Expr_block b -> paren "block-expr" [ block b ]
  | Ast.Expr_if i ->
      paren "if"
        ((if i.Ast.if_comptime then [ "comptime" ] else [])
        @ [ expr i.Ast.if_cond ]
        @ (match i.Ast.if_capture with
          | Some id -> [ paren "capture" [ id.Ast.name ] ]
          | None -> [])
        @ [ block i.Ast.if_then ]
        @
        match i.Ast.if_else with
        | Some (Ast.Else_block b) -> [ paren "else" [ block b ] ]
        | Some (Ast.Else_if e) -> [ paren "else" [ expr e ] ]
        | None -> [])
  | Ast.Expr_switch (scrutinee, arms) ->
      paren "switch" (expr scrutinee :: List.map arm arms)
  | Ast.Expr_while (label, cond, capture, body) ->
      paren "while"
        ((match label with
           | Some id -> [ paren "label" [ id.Ast.name ] ]
           | None -> [])
        @ [ expr cond ]
        @ (match capture with
          | Some id -> [ paren "capture" [ id.Ast.name ] ]
          | None -> [])
        @ [ block body ])
  | Ast.Expr_closure (sig_, body) -> paren "closure" [ fn_sig sig_; block body ]
  | Ast.Expr_intrinsic (name, args) ->
      paren "intrinsic" (("@" ^ name.Ast.name) :: List.map expr args)
  | Ast.Expr_type t -> paren "type-expr" [ ty t ]
  | Ast.Expr_unsafe b -> paren "unsafe" [ block b ]
  | Ast.Expr_comptime b -> paren "comptime" [ block b ]
  | Ast.Expr_asm (template, operands) ->
      paren "asm"
        (literal template
        :: List.map
             (fun (operand, role) ->
               paren "operand" [ expr operand; role.Ast.name ])
             operands)
  | Ast.Expr_unreachable -> "(unreachable)"
  | Ast.Expr_invalid -> "(invalid)"

and arm a =
  paren "arm"
    ((match a.Ast.arm_pat with
       | Some pat -> [ pattern pat ]
       | None -> [ "else" ])
    @ (match a.Ast.arm_guard with
      | Some g -> [ paren "guard" [ expr g ] ]
      | None -> [])
    @ (match a.Ast.arm_payload with
      | [] -> []
      | names -> [ paren "payload" (List.map (fun id -> id.Ast.name) names) ])
    @ [ block a.Ast.arm_body ])

and block b = paren "block" (List.map stmt b.Ast.bstmts)

and stmt s =
  match s.Ast.sdesc with
  | Ast.Stmt_decl item -> paren "decl" [ item_to_string item ]
  | Ast.Stmt_expr e -> paren "expr-stmt" [ expr e ]
  | Ast.Stmt_assign (target, op, value) ->
      paren "assign"
        [
          (match target with
          | Ast.Target_expr e -> expr e
          | Ast.Target_pattern pat -> pattern pat);
          assign_op op;
          expr value;
        ]
  | Ast.Stmt_return value ->
      paren "return" (match value with Some e -> [ expr e ] | None -> [])
  | Ast.Stmt_break (label, value) ->
      paren "break"
        ((match label with
           | Some id -> [ paren "label" [ id.Ast.name ] ]
           | None -> [])
        @ match value with Some e -> [ expr e ] | None -> [])
  | Ast.Stmt_continue label ->
      paren "continue"
        (match label with
        | Some id -> [ paren "label" [ id.Ast.name ] ]
        | None -> [])
  | Ast.Stmt_defer e -> paren "defer" [ expr e ]
  | Ast.Stmt_errdefer e -> paren "errdefer" [ expr e ]
  | Ast.Stmt_for (label, pat, iterable, body) ->
      paren "for"
        ((match label with
           | Some id -> [ paren "label" [ id.Ast.name ] ]
           | None -> [])
        @ [ pattern pat; expr iterable; block body ])
  | Ast.Stmt_invalid -> "(stmt-invalid)"

and assign_op = function
  | Ast.Assign -> "="
  | Ast.Assign_add -> "+="
  | Ast.Assign_sub -> "-="
  | Ast.Assign_mul -> "*="
  | Ast.Assign_div -> "/="
  | Ast.Assign_rem -> "%="
  | Ast.Assign_bit_and -> "&="
  | Ast.Assign_bit_or -> "|="
  | Ast.Assign_bit_xor -> "^="
  | Ast.Assign_shl -> "<<="
  | Ast.Assign_shr -> ">>="
  | Ast.Assign_add_sat -> "+|="
  | Ast.Assign_sub_sat -> "-|="
  | Ast.Assign_mul_sat -> "*|="

and binding_kind = function
  | Ast.Bind_const -> "const"
  | Ast.Bind_comptime_const -> "comptime-const"
  | Ast.Bind_var -> "var"

and binding b =
  paren (binding_kind b.Ast.bkind)
    ([ visibility b.Ast.bvis; pattern b.Ast.bpattern ]
    @ (match b.Ast.bty with Some t -> [ ty t ] | None -> [])
    @ match b.Ast.binit with Some e -> [ expr e ] | None -> [])

and variant v =
  paren "variant"
    ((v.Ast.vname.Ast.name :: List.map attribute v.Ast.vattrs)
    @ List.map field v.Ast.vpayload
    @
    match v.Ast.vdiscriminant with
    | Some e -> [ paren "discriminant" [ expr e ] ]
    | None -> [])

and item_to_string item =
  let prefix =
    List.map attribute item.Ast.iattrs
    @ List.map
        (fun d ->
          paren "doc" [ Token.doc_style_to_string d.Ast.dstyle; d.Ast.dtext ])
        item.Ast.idocs
  in
  let body =
    match item.Ast.idesc with
    | Ast.Item_fn
        {
          fname;
          fowner;
          fowner_binders;
          funsafe;
          fvis;
          fsig;
          fextern;
          fbody;
          _;
        } ->
        paren "fn"
          ([
             visibility fvis;
             (match fowner with
             | Some o when fowner_binders <> [] ->
                 Ast.ty_display fowner_binders o ^ "." ^ fname.Ast.name
             | Some o -> ty o ^ "." ^ fname.Ast.name
             | None -> fname.Ast.name);
           ]
          @ (if funsafe then [ "unsafe" ] else [])
          @ (match fextern with
            | Some linkage -> [ paren "extern" [ linkage ] ]
            | None -> [])
          @ [ fn_sig fsig ]
          @ match fbody with Some b -> [ block b ] | None -> [])
    | Ast.Item_struct { sname; svis; sfields } ->
        paren "struct"
          (visibility svis :: sname.Ast.name :: List.map field sfields)
    | Ast.Item_enum { ename; evis; ebacking; eerror; evariants } ->
        paren "enum"
          ([ visibility evis; ename.Ast.name ]
          @ (if eerror then [ "error" ] else [])
          @ (match ebacking with
            | Some t -> [ paren "backing" [ ty t ] ]
            | None -> [])
          @ List.map variant evariants)
    | Ast.Item_type_alias { tname; tvis; tty } ->
        paren "type-alias" [ visibility tvis; tname.Ast.name; ty tty ]
    | Ast.Item_binding b -> binding b
    | Ast.Item_test { test_name; test_bench; test_body } ->
        paren
          (if test_bench then "bench" else "test")
          [ literal test_name; block test_body ]
    | Ast.Item_comptime (_, e) -> paren "comptime-item" [ expr e ]
    | Ast.Item_invalid -> "(item-invalid)"
  in
  match prefix with [] -> body | _ -> paren "item" (prefix @ [ body ])

let expr_to_string = expr
let stmt_to_string = stmt
let type_to_string = ty

let file_to_string file =
  match file.Ast.fitems with
  | [] -> "(file)"
  | items -> String.concat "\n" (List.map item_to_string items)
