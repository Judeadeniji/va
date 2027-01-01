open Hir

let join = String.concat " "

(* Canonical defining paths display as their module basename: identity
   is the full path, but diagnostics should read [nb.P], not a tmpdir. *)
let rec demangle segment =
  (* Type function instantiations are named [List$i32] internally;
     diagnostics show the source form [List(i32)]. *)
  let is_hash s =
    String.length s = 8
    && String.for_all
         (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
         s
  in
  match String.split_on_char '$' segment with
  | [] | [ _ ] -> segment
  | name :: hash :: args when is_hash hash && args <> [] ->
      (* Cross-module instantiation [List$<module hash>$u8]: the hash
         is module identity, not a type argument. *)
      demangle (name ^ "$" ^ String.concat "$" args)
  | owner :: method_name :: hash :: args when is_hash hash && args <> [] ->
      (* Instantiated method [List$deinit$<module hash>$u8]. *)
      owner ^ "." ^ demangle (method_name ^ "$" ^ String.concat "$" args)
  | name :: args ->
      let rec decode arg =
        let strip prefix =
          if String.starts_with ~prefix arg then
            Some
              (String.sub arg (String.length prefix)
                 (String.length arg - String.length prefix))
          else None
        in
        match strip "cslice_" with
        | Some rest -> "[]const " ^ decode rest
        | None -> (
            match strip "slice_" with
            | Some rest -> "[]" ^ decode rest
            | None -> (
                match strip "manyptr_" with
                | Some rest -> "[*]" ^ decode rest
                | None -> (
                    match strip "opt_" with
                    | Some rest -> "?" ^ decode rest
                    | None -> (
                        match strip "ptr_" with
                        | Some rest -> "*" ^ decode rest
                        | None ->
                            if String.contains arg '_' then
                              String.map
                                (fun c -> if c = '_' then '.' else c)
                                arg
                            else arg))))
      in
      name ^ "(" ^ String.concat ", " (List.map decode args) ^ ")"

let display_segment segment =
  match String.rindex_opt segment '/' with
  | None -> demangle segment
  | Some i ->
      let base = String.sub segment (i + 1) (String.length segment - i - 1) in
      if String.ends_with ~suffix:".va" base then
        String.sub base 0 (String.length base - 3)
      else demangle base

(* The allocator types are defined in the [mem] package and reached
   as [mem.heap.Gpa] and siblings; their canonical identity is
   [mem] plus the type name, which is not a spelling a user can
   write, so diagnostics name the namespace. *)
let heap_type_names =
  [
    "Fixed";
    "Arena";
    "Gpa";
    "GpaStats";
    "DebugAllocator";
    "DebugConfig";
    "DebugViolation";
  ]

let path = function
  | [ "mem"; name ] when List.mem name heap_type_names -> "mem.heap." ^ name
  | [ identity; name ]
    when String.starts_with ~prefix:"mem/src/heap/" identity
         && List.mem name heap_type_names ->
      "mem.heap." ^ name
  | p -> String.concat "." (List.map display_segment p)

let int_width = function
  | I8 -> "i8"
  | I16 -> "i16"
  | I32 -> "i32"
  | I64 -> "i64"
  | Isize -> "isize"
  | U8 -> "u8"
  | U16 -> "u16"
  | U32 -> "u32"
  | U64 -> "u64"
  | Usize -> "usize"

let rec ty_to_string = function
  | Ty_void -> "void"
  | Ty_never -> "never"
  | Ty_bool -> "bool"
  | Ty_int w -> int_width w
  | Ty_float n -> "f" ^ string_of_int n
  | Ty_char -> "char"
  | Ty_str -> "str"
  | Ty_named p -> path p
  | Ty_optional t -> "?" ^ ty_to_string t
  | Ty_pointer t -> "*" ^ ty_to_string t
  | Ty_many_pointer t -> "[*]" ^ ty_to_string t
  | Ty_sentinel_pointer (s, t) ->
      "[*:" ^ Option.value s ~default:"" ^ "]" ^ ty_to_string t
  | Ty_slice (t, true) -> "[]const " ^ ty_to_string t
  | Ty_slice (t, false) -> "[]" ^ ty_to_string t
  | Ty_array (n, t) ->
      "["
      ^ (match n with Some n -> string_of_int n | None -> "?")
      ^ "]" ^ ty_to_string t
  | Ty_vec (t, n) -> "vec(" ^ ty_to_string t ^ ", " ^ string_of_int n ^ ")"
  | Ty_tuple ts -> "[" ^ String.concat ", " (List.map ty_to_string ts) ^ "]"
  | Ty_range t -> "range(" ^ ty_to_string t ^ ")"
  | Ty_record fs ->
      "{"
      ^ join
          (List.map
             (fun (n, t, opt) ->
               n ^ (if opt then "?" else "") ^ ": " ^ ty_to_string t)
             fs)
      ^ "}"
  | Ty_fn f ->
      "(fn ("
      ^ join
          (List.map
             (fun (n, t, rest) ->
               (if rest then "..." else "")
               ^ Option.value n ~default:"_"
               ^ ": " ^ ty_to_string t)
             f.params)
      ^ (if f.variadic then " ..." else "")
      ^ "): " ^ ty_to_string f.ret ^ ")"
  | Ty_union ts -> "(" ^ String.concat " | " (List.map ty_to_string ts) ^ ")"
  | Ty_error_union (t, []) -> "(" ^ ty_to_string t ^ " | error)"
  | Ty_error_union (t, es) ->
      "(" ^ ty_to_string t ^ " | "
      ^ String.concat " | " (List.map path es)
      ^ ")"
  | Ty_error -> "error"
  | Ty_join_handle t -> "thread.JoinHandle(" ^ ty_to_string t ^ ")"
  | Ty_literal s -> s
  | Ty_null -> "null"
  | Ty_module p -> "(module " ^ display_segment p ^ ")"
  | Ty_type -> "type"
  | Ty_invalid -> "<invalid>"

let unop = function
  | Va_syntax.Ast.Neg -> "-"
  | Va_syntax.Ast.Not -> "!"
  | Va_syntax.Ast.Bit_not -> "~"
  | Va_syntax.Ast.Addr -> "&"
  | Va_syntax.Ast.Deref -> "*"

let binop = function
  | Va_syntax.Ast.Add -> "+"
  | Va_syntax.Ast.Sub -> "-"
  | Va_syntax.Ast.Mul -> "*"
  | Va_syntax.Ast.Div -> "/"
  | Va_syntax.Ast.Rem -> "%"
  | Va_syntax.Ast.Add_wrap -> "+%"
  | Va_syntax.Ast.Sub_wrap -> "-%"
  | Va_syntax.Ast.Mul_wrap -> "*%"
  | Va_syntax.Ast.Add_sat -> "+|"
  | Va_syntax.Ast.Sub_sat -> "-|"
  | Va_syntax.Ast.Mul_sat -> "*|"
  | Va_syntax.Ast.Shl -> "<<"
  | Va_syntax.Ast.Shr -> ">>"
  | Va_syntax.Ast.Bit_and -> "&"
  | Va_syntax.Ast.Bit_xor -> "^"
  | Va_syntax.Ast.Bit_or -> "|"
  | Va_syntax.Ast.Eq -> "=="
  | Va_syntax.Ast.Not_eq -> "!="
  | Va_syntax.Ast.Lt -> "<"
  | Va_syntax.Ast.Le -> "<="
  | Va_syntax.Ast.Gt -> ">"
  | Va_syntax.Ast.Ge -> ">="
  | Va_syntax.Ast.And -> "&&"
  | Va_syntax.Ast.Is_type -> "is"
  | Va_syntax.Ast.Or -> "||"

let assign_op = function
  | Va_syntax.Ast.Assign -> "="
  | Va_syntax.Ast.Assign_add -> "+="
  | Va_syntax.Ast.Assign_sub -> "-="
  | Va_syntax.Ast.Assign_mul -> "*="
  | Va_syntax.Ast.Assign_div -> "/="
  | Va_syntax.Ast.Assign_rem -> "%="
  | Va_syntax.Ast.Assign_bit_and -> "&="
  | Va_syntax.Ast.Assign_bit_or -> "|="
  | Va_syntax.Ast.Assign_bit_xor -> "^="
  | Va_syntax.Ast.Assign_shl -> "<<="
  | Va_syntax.Ast.Assign_shr -> ">>="
  | Va_syntax.Ast.Assign_add_sat -> "+|="
  | Va_syntax.Ast.Assign_sub_sat -> "-|="
  | Va_syntax.Ast.Assign_mul_sat -> "*|="

let call_kind = function
  | Call_normal -> "call"
  | Call_extern -> "extern-call"
  | Call_conversion -> "convert"
  | Call_method -> "method-call"
  | Call_fmt -> "fmt-call"

(* Like [ty_to_string] but canonical paths keep their parent directory,
   so same-basename modules from different directories stay distinct in
   diagnostics ([a/p.P] versus [b/p.P]). *)
let display_segment_qualified segment =
  match String.rindex_opt segment '/' with
  | None -> segment
  | Some i -> (
      let base = display_segment segment in
      let dir = String.sub segment 0 i in
      match String.rindex_opt dir '/' with
      | None -> base
      | Some j ->
          String.sub dir (j + 1) (String.length dir - j - 1) ^ "/" ^ base)

(* Like [ty_to_string] but canonical paths keep their parent directory,
   so same-basename modules from different directories stay distinct in
   diagnostics ([a/p.P] versus [b/p.P]). *)
let display_segment_qualified segment =
  match String.rindex_opt segment '/' with
  | None -> segment
  | Some i -> (
      let base = display_segment segment in
      let dir = String.sub segment 0 i in
      match String.rindex_opt dir '/' with
      | None -> base
      | Some j ->
          String.sub dir (j + 1) (String.length dir - j - 1) ^ "/" ^ base)

let rec ty_to_string_qualified ty =
  match ty with
  | Ty_named p -> String.concat "." (List.map display_segment_qualified p)
  | Ty_optional t -> "?" ^ ty_to_string_qualified t
  | Ty_pointer t -> "*" ^ ty_to_string_qualified t
  | Ty_slice (t, c) ->
      "[]" ^ (if c then "const " else "") ^ ty_to_string_qualified t
  | Ty_array (n, t) ->
      "["
      ^ (match n with Some n -> string_of_int n | None -> "?")
      ^ "]" ^ ty_to_string_qualified t
  | Ty_vec (t, n) ->
      "vec(" ^ ty_to_string_qualified t ^ ", " ^ string_of_int n ^ ")"
  | Ty_tuple ts ->
      "(" ^ String.concat ", " (List.map ty_to_string_qualified ts) ^ ")"
  | _ -> ty_to_string ty

(* Display a pair of types for a mismatch: qualify both when the short
   forms would look identical. *)
let mismatch_pair expected found =
  let e = ty_to_string expected and f = ty_to_string found in
  if e = f && expected <> found then
    (ty_to_string_qualified expected, ty_to_string_qualified found)
  else (e, f)

let rec expr_to_string e =
  let body =
    match e.edesc with
    | Expr_literal (_, s) -> "(literal " ^ s ^ ")"
    | Expr_null -> "null"
    | Expr_name p -> "(name " ^ path p ^ ")"
    | Expr_dot_shorthand n -> "(dot " ^ n ^ ")"
    | Expr_unary (op, x) -> "(unary " ^ unop op ^ " " ^ expr_to_string x ^ ")"
    | Expr_binary (op, a, b) ->
        "(binary " ^ binop op ^ " " ^ expr_to_string a ^ " " ^ expr_to_string b
        ^ ")"
    | Expr_range (a, b, incl) ->
        "(range " ^ opt_expr a ^ " " ^ opt_expr b ^ " "
        ^ (if incl then "inclusive" else "exclusive")
        ^ ")"
    | Expr_call (kind, f, args) ->
        "(" ^ call_kind kind ^ " " ^ expr_to_string f
        ^ (if args = [] then "" else " " ^ join (List.map arg_to_string args))
        ^ ")"
    | Expr_field (x, n) -> "(field " ^ expr_to_string x ^ " " ^ n ^ ")"
    | Expr_tuple_index (x, i) ->
        "(tuple-index " ^ expr_to_string x ^ " " ^ string_of_int i ^ ")"
    | Expr_index (x, i) ->
        "(index " ^ expr_to_string x ^ " " ^ expr_to_string i ^ ")"
    | Expr_slice (x, a, b, incl) ->
        "(slice " ^ expr_to_string x ^ " " ^ opt_expr a ^ " " ^ opt_expr b ^ " "
        ^ (if incl then "inclusive" else "exclusive")
        ^ ")"
    | Expr_propagate x -> "(propagate " ^ expr_to_string x ^ ")"
    | Expr_unwrap_optional x -> "(unwrap " ^ expr_to_string x ^ ")"
    | Expr_list xs -> "(list " ^ join (List.map expr_to_string xs) ^ ")"
    | Expr_record (name, fs) ->
        "(record "
        ^ (match name with Some p -> path p ^ " " | None -> "")
        ^ join
            (List.map (fun (n, x) -> "(" ^ n ^ " " ^ expr_to_string x ^ ")") fs)
        ^ ")"
    | Expr_block b -> block_to_string b
    | Expr_if (c, cap, t, e, _) ->
        "(if " ^ expr_to_string c
        ^ (match cap with Some n -> " |" ^ n ^ "|" | None -> "")
        ^ " " ^ block_to_string t
        ^ (match e with
          | None -> ""
          | Some (Else_block b) -> " (else " ^ block_to_string b ^ ")"
          | Some (Else_if x) -> " (else " ^ expr_to_string x ^ ")")
        ^ ")"
    | Expr_switch (x, arms) ->
        "(switch " ^ expr_to_string x ^ " "
        ^ join (List.map arm_to_string arms)
        ^ ")"
    | Expr_while (label, c, cap, b) ->
        "(while "
        ^ (match label with Some l -> ":" ^ l ^ " " | None -> "")
        ^ expr_to_string c
        ^ (match cap with Some n -> " |" ^ n ^ "|" | None -> "")
        ^ " " ^ block_to_string b ^ ")"
    | Expr_closure (sig_, params, _captures, b) ->
        "(closure " ^ ty_to_string (Ty_fn sig_) ^ " ("
        ^ join (List.map (fun (n, t, _) -> n ^ ": " ^ ty_to_string t) params)
        ^ ") " ^ block_to_string b ^ ")"
    | Expr_intrinsic (n, ty_arg, field, args) ->
        "(intrinsic @" ^ n
        ^ (match ty_arg with
          | Some t -> " (type " ^ ty_to_string t ^ ")"
          | None -> "")
        ^ (match field with Some f -> " " ^ f | None -> "")
        ^ (if args = [] then "" else " " ^ join (List.map expr_to_string args))
        ^ ")"
    | Expr_type t -> "(type " ^ ty_to_string t ^ ")"
    | Expr_unsafe b -> "(unsafe " ^ block_to_string b ^ ")"
    | Expr_comptime b -> "(comptime " ^ block_to_string b ^ ")"
    | Expr_asm (s, ops) ->
        "(asm " ^ s ^ " "
        ^ join
            (List.map
               (fun (x, n) -> "(" ^ expr_to_string x ^ " " ^ n ^ ")")
               ops)
        ^ ")"
    | Expr_unreachable -> "unreachable"
    | Expr_invalid -> "<invalid>"
  in
  "(: " ^ body ^ " " ^ ty_to_string e.ety ^ ")"

and opt_expr = function None -> "_" | Some e -> expr_to_string e

and arg_to_string a =
  (match a.aname with Some n -> n ^ ": " | None -> "")
  ^ (if a.aspread then "..." else "")
  ^ expr_to_string a.aexpr

and pattern_to_string p =
  match p.pdesc with
  | Pat_wildcard -> "_"
  | Pat_name n -> n
  | Pat_tuple ps -> "[" ^ join (List.map pattern_to_string ps) ^ "]"
  | Pat_record (name, fs) ->
      "(" ^ path name ^ " "
      ^ join
          (List.map
             (fun (n, q) -> "(" ^ n ^ " " ^ pattern_to_string q ^ ")")
             fs)
      ^ ")"
  | Pat_literal (_, s) -> s
  | Pat_range (a, b, incl) ->
      "(" ^ expr_to_string a
      ^ (if incl then "..=" else "..")
      ^ expr_to_string b ^ ")"
  | Pat_path p -> path p
  | Pat_type t -> ty_to_string t
  | Pat_invalid -> "<invalid>"

and arm_to_string a =
  "(case "
  ^ (match a.apat with None -> "else" | Some p -> pattern_to_string p)
  ^ (match a.aguard with Some g -> " if " ^ expr_to_string g | None -> "")
  ^ (if a.apayload = [] then ""
     else
       " |"
       ^ join (List.map (fun (_, n, t) -> n ^ ": " ^ ty_to_string t) a.apayload)
       ^ "|")
  ^ " " ^ block_to_string a.abody ^ ")"

and block_to_string b =
  "(block: " ^ ty_to_string b.bty
  ^ (if b.bstmts = [] then "" else " " ^ join (List.map stmt_to_string b.bstmts))
  ^ ")"

and stmt_to_string s =
  match s.sdesc with
  | Stmt_decl i -> item_to_string i
  | Stmt_expr e -> expr_to_string e
  | Stmt_assign (t, op, e) ->
      "(assign " ^ assign_op op ^ " " ^ target_to_string t ^ " "
      ^ expr_to_string e ^ ")"
  | Stmt_return e ->
      "(return"
      ^ (match e with Some e -> " " ^ expr_to_string e | None -> "")
      ^ ")"
  | Stmt_break (label, e) ->
      "(break"
      ^ (match label with Some l -> " :" ^ l | None -> "")
      ^ (match e with Some e -> " " ^ expr_to_string e | None -> "")
      ^ ")"
  | Stmt_continue label ->
      "(continue" ^ (match label with Some l -> " :" ^ l | None -> "") ^ ")"
  | Stmt_defer e -> "(defer " ^ expr_to_string e ^ ")"
  | Stmt_errdefer e -> "(errdefer " ^ expr_to_string e ^ ")"
  | Stmt_for (label, p, it, b) ->
      "(for "
      ^ (match label with Some l -> ":" ^ l ^ " " | None -> "")
      ^ pattern_to_string p ^ " in " ^ expr_to_string it ^ " "
      ^ block_to_string b ^ ")"
  | Stmt_invalid -> "<invalid-stmt>"

and target_to_string = function
  | Target_expr e -> expr_to_string e
  | Target_pattern p -> pattern_to_string p

and vis_to_string = function Private -> "" | Pub -> "pub "

and binding_kind = function
  | Bind_const -> "const"
  | Bind_comptime_const -> "comptime-const"
  | Bind_var -> "var"

and item_to_string i =
  match i.idesc with
  | Item_fn f ->
      "(" ^ vis_to_string f.fvis
      ^ (match f.fextern with Some s -> "extern " ^ s ^ " " | None -> "")
      ^ "fn " ^ f.fname ^ " ("
      ^ join
          (List.map
             (fun p ->
               (if p.prest then "..." else "")
               ^ (if p.pcomptime then "comptime " else "")
               ^ Option.value p.pname ~default:"_"
               ^ ": " ^ ty_to_string p.pty)
             f.fparams)
      ^ (if f.fvariadic then " ..." else "")
      ^ "): " ^ ty_to_string f.fret
      ^ (match f.fbody with Some b -> " " ^ block_to_string b | None -> "")
      ^ ")"
  | Item_struct s ->
      "(" ^ vis_to_string s.svis ^ "struct " ^ s.sname ^ " ("
      ^ join
          (List.map
             (fun f ->
               f.fname
               ^ (if f.foptional then "?" else "")
               ^ ": " ^ ty_to_string f.fty)
             s.sfields)
      ^ "))"
  | Item_enum e ->
      "(" ^ vis_to_string e.evis ^ "enum"
      ^ (if e.eerror then "(error)" else "")
      ^ " " ^ e.ename
      ^ (match e.ebacking with Some t -> ": " ^ ty_to_string t | None -> "")
      ^ " ("
      ^ join
          (List.map
             (fun v ->
               v.vname
               ^ (if v.vpayload = [] then ""
                  else
                    "("
                    ^ join
                        (List.map
                           (fun f -> f.fname ^ ": " ^ ty_to_string f.fty)
                           v.vpayload)
                    ^ ")")
               ^
               match v.vdiscriminant with
               | Some d -> " = " ^ expr_to_string d
               | None -> "")
             e.evariants)
      ^ "))"
  | Item_type_alias a ->
      "(" ^ vis_to_string a.tvis ^ "type " ^ a.tname ^ " = "
      ^ ty_to_string a.tty ^ ")"
  | Item_binding b ->
      "(" ^ vis_to_string b.bvis ^ binding_kind b.bkind ^ " "
      ^ pattern_to_string b.bpattern
      ^ ": " ^ ty_to_string b.bty
      ^ (match b.binit with Some e -> " = " ^ expr_to_string e | None -> "")
      ^ ")"
  | Item_test t ->
      "("
      ^ (if t.test_bench then "bench " else "test ")
      ^ t.test_name ^ " "
      ^ block_to_string t.test_body
      ^ ")"
  | Item_pruned -> "(pruned)"
  | Item_invalid -> "<invalid-item>"

let module_to_string m =
  "(module " ^ m.mname
  ^ (if m.mitems = [] then ""
     else "\n" ^ String.concat "\n" (List.map item_to_string m.mitems))
  ^ ")"
