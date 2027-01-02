open Va_hir

let ty = Hir_pp.ty_to_string
let value v = "%v" ^ string_of_int v.Mir.vid
let slot s = "%" ^ s.Mir.sname ^ "." ^ string_of_int s.Mir.sid
let values vs = String.concat ", " (List.map value vs)
let path p = String.concat "." p

let binop = function
  | Va_syntax.Ast.Add -> "add"
  | Va_syntax.Ast.Sub -> "sub"
  | Va_syntax.Ast.Mul -> "mul"
  | Va_syntax.Ast.Div -> "div"
  | Va_syntax.Ast.Rem -> "rem"
  | Va_syntax.Ast.Add_wrap -> "add_wrap"
  | Va_syntax.Ast.Sub_wrap -> "sub_wrap"
  | Va_syntax.Ast.Mul_wrap -> "mul_wrap"
  | Va_syntax.Ast.Add_sat -> "add_sat"
  | Va_syntax.Ast.Sub_sat -> "sub_sat"
  | Va_syntax.Ast.Mul_sat -> "mul_sat"
  | Va_syntax.Ast.Shl -> "shl"
  | Va_syntax.Ast.Shr -> "shr"
  | Va_syntax.Ast.Bit_and -> "bit_and"
  | Va_syntax.Ast.Bit_xor -> "bit_xor"
  | Va_syntax.Ast.Bit_or -> "bit_or"
  | Va_syntax.Ast.Eq -> "eq"
  | Va_syntax.Ast.Not_eq -> "not_eq"
  | Va_syntax.Ast.Lt -> "lt"
  | Va_syntax.Ast.Le -> "le"
  | Va_syntax.Ast.Gt -> "gt"
  | Va_syntax.Ast.Ge -> "ge"
  | Va_syntax.Ast.And -> "and"
  | Va_syntax.Ast.Is_type -> "is_type"
  | Va_syntax.Ast.Or -> "or"

let unop = function
  | Va_syntax.Ast.Neg -> "neg"
  | Va_syntax.Ast.Not -> "not"
  | Va_syntax.Ast.Bit_not -> "bit_not"
  | Va_syntax.Ast.Addr -> "addr"
  | Va_syntax.Ast.Deref -> "deref"

let instr_desc = function
  | Mir.Const (_, text) -> "const " ^ text
  | Mir.Null -> "null"
  | Mir.Zero t -> "zero " ^ ty t
  | Mir.Alloca s -> "alloca " ^ slot s ^ ": " ^ ty s.Mir.sty
  | Mir.Load s -> "load " ^ slot s
  | Mir.Store (s, v) -> "store " ^ slot s ^ ", " ^ value v
  | Mir.Load_ptr v -> "load_ptr " ^ value v
  | Mir.Store_ptr (a, v) -> "store_ptr " ^ value a ^ ", " ^ value v
  | Mir.Addr_of s -> "addr_of " ^ slot s
  | Mir.Field_addr (v, f) -> "field_addr " ^ value v ^ ", " ^ f
  | Mir.Index_addr (v, i) -> "index_addr " ^ value v ^ ", " ^ value i
  | Mir.Binary (op, a, b, checked) ->
      binop op
      ^ (if checked then ".checked " else " ")
      ^ value a ^ ", " ^ value b
  | Mir.Unary (op, v) -> unop op ^ " " ^ value v
  | Mir.Call (callee, args, kind) ->
      let kind_s =
        match kind with
        | Mir.Call_direct -> "call"
        | Mir.Call_indirect -> "call_indirect"
        | Mir.Call_method -> "call_method"
        | Mir.Call_extern -> "call_extern"
      in
      kind_s ^ " " ^ value callee ^ "(" ^ values args ^ ")"
  | Mir.Intrinsic (name, ty_arg, field, args) ->
      "intrinsic @" ^ name ^ "("
      ^ (match ty_arg with
        | Some t -> Va_hir.Hir_pp.ty_to_string t
        | None -> "")
      ^ (match field with Some f -> ", " ^ f | None -> "")
      ^ (if args = [] then "" else values args)
      ^ ")"
  | Mir.Convert (v, t) -> "convert " ^ value v ^ " to " ^ ty t
  | Mir.Aggregate (kind, vs) ->
      let kind_s =
        match kind with
        | Mir.Agg_tuple -> "tuple"
        | Mir.Agg_array -> "array"
        | Mir.Agg_record (None, _) -> "record"
        | Mir.Agg_record (Some p, _) -> "record " ^ path p
        | Mir.Agg_variant p -> "variant " ^ path p
      in
      "aggregate " ^ kind_s ^ " (" ^ values vs ^ ")"
  | Mir.Extract (v, f) -> "extract " ^ value v ^ ", " ^ f
  | Mir.Make_optional None -> "make_optional none"
  | Mir.Make_optional (Some v) -> "make_optional some " ^ value v
  | Mir.Make_error_union (v, is_error) ->
      "make_error_union " ^ value v ^ if is_error then ", error" else ", ok"
  | Mir.Is_error v -> "is_error " ^ value v
  | Mir.Unwrap_error v -> "unwrap_error " ^ value v
  | Mir.Unwrap_optional v -> "unwrap_optional " ^ value v
  | Mir.Is_null v -> "is_null " ^ value v
  | Mir.Make_slice (base, start, len) ->
      "make_slice " ^ value base ^ ", " ^ value start ^ ", " ^ value len
  | Mir.Slice_len v -> "slice_len " ^ value v
  | Mir.Bounds_check (index, len) ->
      "bounds_check " ^ value index ^ ", " ^ value len
  | Mir.Utf8_boundary_check (base, index, len) ->
      "utf8_boundary_check " ^ value base ^ ", " ^ value index ^ ", "
      ^ value len
  | Mir.Make_range (lo, hi, inclusive) ->
      "make_range " ^ value lo ^ ", " ^ value hi
      ^ if inclusive then ", inclusive" else ", exclusive"
  | Mir.Closure (name, captures) ->
      "closure " ^ name ^ " (" ^ values captures ^ ")"
  | Mir.Asm (template, operands, clobbers) ->
      "asm "
      ^ Printf.sprintf "%S" template
      ^ " ("
      ^ values (List.map fst operands)
      ^ ")"
      ^
      if clobbers = [] then ""
      else " clobbers(" ^ String.concat "," clobbers ^ ")"
  | Mir.Global_ref p -> "global_ref " ^ path p
  | Mir.Fn_ref p -> "fn_ref " ^ path p
  | Mir.Fn_value p -> "fn_value " ^ path p
  | Mir.Discriminant (v, p) -> "is_variant " ^ value v ^ ", " ^ path p
  | Mir.Defer_mark (slot, mark) ->
      (match mark with
        | Mir.Defer_register -> "defer_register "
        | Mir.Errdefer_register -> "errdefer_register "
        | Mir.Defer_cleanup -> "defer_cleanup ")
      ^ slot.Mir.sname

let instr_to_string (i : Mir.instr) =
  let lhs =
    match i.Mir.iresult with
    | Some v -> value v ^ ": " ^ ty v.Mir.vty ^ " = "
    | None -> ""
  in
  let unwind =
    match i.Mir.iunwind with
    | Some bid -> " unwind bb" ^ string_of_int bid
    | None -> ""
  in
  "  " ^ lhs ^ instr_desc i.Mir.idesc ^ unwind

let terminator_to_string (t : Mir.terminator) =
  "  "
  ^
  match t.Mir.tdesc with
  | Mir.Jump (bid, args) ->
      "jump bb" ^ string_of_int bid ^ "(" ^ values args ^ ")"
  | Mir.Branch (cond, then_bid, then_args, else_bid, else_args, _) ->
      "branch " ^ value cond ^ ", bb" ^ string_of_int then_bid ^ "("
      ^ values then_args ^ "), bb" ^ string_of_int else_bid ^ "("
      ^ values else_args ^ ")"
  | Mir.Switch (scrutinee, cases, default) ->
      "switch " ^ value scrutinee ^ " ["
      ^ String.concat ", "
          (List.map (fun (k, bid) -> k ^ " -> bb" ^ string_of_int bid) cases)
      ^ "] default bb" ^ string_of_int default
  | Mir.Return None -> "return"
  | Mir.Return (Some v) -> "return " ^ value v
  | Mir.Trap kind -> "trap " ^ Mir.trap_kind_to_string kind
  | Mir.Resume_panic -> "resume_panic"

let block_to_string (b : Mir.block) =
  let params =
    match b.Mir.bparams with
    | [] -> ""
    | ps ->
        "("
        ^ String.concat ", "
            (List.map (fun v -> value v ^ ": " ^ ty v.Mir.vty) ps)
        ^ ")"
  in
  ("bb" ^ string_of_int b.Mir.bid ^ " " ^ b.Mir.bname ^ params ^ ":")
  :: List.map instr_to_string b.Mir.binstrs
  @ [ terminator_to_string b.Mir.bterm ]
  |> String.concat "\n"

let fn_to_string (f : Mir.fn) =
  let params =
    String.concat ", "
      (List.map (fun v -> value v ^ ": " ^ ty v.Mir.vty) f.Mir.fparams)
  in
  ("fn " ^ f.Mir.fname ^ "(" ^ params ^ "): " ^ ty f.Mir.fret ^ " {")
  :: List.map block_to_string f.Mir.fblocks
  @ [ "}" ]
  |> String.concat "\n"

let module_to_string (m : Mir.module_) =
  let globals =
    List.map
      (fun g -> "global " ^ g.Mir.gname ^ ": " ^ ty g.Mir.gty)
      m.Mir.mglobals
  in
  String.concat "\n\n" (globals @ List.map fn_to_string m.Mir.mfns)
