module A = Va_syntax.Ast
module H = Va_hir.Hir

(* Source-form rendering of types for editor display, both as
   written in the AST (annotations, signatures) and as resolved by
   the typechecker in HIR (inferred types). Array lengths render
   when known: [3]i32, never [_] for a length the compiler knows. *)

(* Comptime expressions in type position, chiefly array lengths and
   sentinel values: [3]i32 and [size]i32 must render the length the
   user wrote, never [_]. Only simple shapes are rendered; anything
   else falls back to a placeholder rather than guessing. *)
let rec render_const_expr (e : A.expr) =
  match e.edesc with
  | A.Expr_literal lit -> lit.ltext
  | A.Expr_name ids -> String.concat "." (List.map (fun i -> i.A.name) ids)
  | A.Expr_field (inner, id) -> render_const_expr inner ^ "." ^ id.name
  | A.Expr_unary (op, inner) ->
      let sign =
        match op with
        | A.Neg -> "-"
        | A.Not -> "!"
        | A.Bit_not -> "~"
        | A.Addr -> "&"
        | A.Deref -> "*"
      in
      sign ^ render_const_expr inner
  | A.Expr_binary (op, a, b) ->
      let symbol =
        match op with
        | A.Add -> "+"
        | A.Sub -> "-"
        | A.Mul -> "*"
        | A.Div -> "/"
        | A.Rem -> "%"
        | _ -> "?"
      in
      "(" ^ render_const_expr a ^ " " ^ symbol ^ " " ^ render_const_expr b ^ ")"
  | A.Expr_intrinsic (id, args) ->
      "@" ^ id.name ^ "("
      ^ String.concat ", " (List.map render_const_expr args)
      ^ ")"
  | A.Expr_type t -> render_ty t
  | _ -> "_"

and render_ty (t : A.ty) =
  match t.tdesc with
  | A.Ty_name ids -> String.concat "." (List.map (fun i -> i.A.name) ids)
  | A.Ty_error -> "error"
  | A.Ty_optional inner -> "?" ^ render_ty inner
  | A.Ty_pointer inner -> "*" ^ render_ty inner
  | A.Ty_many_pointer inner -> "[*]" ^ render_ty inner
  | A.Ty_sentinel_pointer (sentinel, inner) ->
      "[*:"
      ^ (match sentinel with Some e -> render_const_expr e | None -> "0")
      ^ "]" ^ render_ty inner
  | A.Ty_slice (is_const, inner) ->
      (if is_const then "[]const " else "[]") ^ render_ty inner
  | A.Ty_array (length, inner) ->
      "[" ^ render_const_expr length ^ "]" ^ render_ty inner
  | A.Ty_tuple elems ->
      "[" ^ String.concat ", " (List.map render_ty elems) ^ "]"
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
             (fun (f : A.field) ->
               f.fname.name
               ^ (if f.foptional then "?" else "")
               ^ ": " ^ render_ty f.fty)
             fields)
      ^ " }"
  | A.Ty_fn sig_ -> (
      "fn"
      ^ (match sig_.capture with
        | Some capture -> "[" ^ capture.name ^ "]"
        | None -> "")
      ^ "("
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

(* Canonical type paths carry module identity in their segments and
   type-function instantiations are mangled ([List$i32]). Display
   keeps the readable form: [collections.List(i32)]. *)
let rec demangle segment =
  match String.split_on_char '$' segment with
  | [] | [ _ ] -> segment
  | name :: args ->
      (* Cross-module instantiations mangle as [List$<hash>$i32];
         the hash is module identity, not a type argument. *)
      let args =
        match args with
        | hash :: rest
          when String.length hash = 8
               && String.for_all
                    (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
                    hash
               && rest <> [] ->
            rest
        | _ -> args
      in
      let rec decode arg =
        let strip prefix =
          if String.starts_with ~prefix arg then
            Some
              (String.sub arg (String.length prefix)
                 (String.length arg - String.length prefix))
          else None
        in
        let prefixed =
          List.find_map
            (fun (prefix, symbol) ->
              Option.map (fun rest -> symbol ^ decode rest) (strip prefix))
            [
              ("slice_", "[]");
              ("opt_", "?");
              ("manyptr_", "[*]");
              ("sentptr_", "[*:0]");
              ("ptr_", "*");
            ]
        in
        match prefixed with
        | Some rendered -> rendered
        | None -> (
            match strip "arr" with
            | Some rest -> (
                match String.index_opt rest '_' with
                | Some i ->
                    let length = String.sub rest 0 i in
                    let elem =
                      String.sub rest (i + 1) (String.length rest - i - 1)
                    in
                    if
                      length <> ""
                      && String.for_all (fun c -> c >= '0' && c <= '9') length
                    then "[" ^ length ^ "]" ^ decode elem
                    else arg
                | None -> arg)
            | None ->
                if String.contains arg '_' then
                  String.map (fun c -> if c = '_' then '.' else c) arg
                else arg)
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

let display_path path = String.concat "." (List.map display_segment path)

let int_width = function
  | H.I8 -> "i8"
  | H.I16 -> "i16"
  | H.I32 -> "i32"
  | H.I64 -> "i64"
  | H.Isize -> "isize"
  | H.U8 -> "u8"
  | H.U16 -> "u16"
  | H.U32 -> "u32"
  | H.U64 -> "u64"
  | H.Usize -> "usize"

(* [atom] parenthesizes unions and function types where a prefix
   operator would otherwise bind ambiguously: [?(i32 | E)]. *)
let rec render_hir_ty ty =
  let atom inner =
    match inner with
    | H.Ty_union _ | H.Ty_error_union _ | H.Ty_fn _ ->
        Option.map (fun s -> "(" ^ s ^ ")") (render_hir_ty inner)
    | _ -> render_hir_ty inner
  in
  let prefix symbol inner = Option.map (fun s -> symbol ^ s) (atom inner) in
  let all tys =
    List.fold_right
      (fun ty acc ->
        match (render_hir_ty ty, acc) with
        | Some rendered, Some rest -> Some (rendered :: rest)
        | _ -> None)
      tys (Some [])
  in
  match ty with
  | H.Ty_void -> Some "void"
  | H.Ty_never -> Some "never"
  | H.Ty_bool -> Some "bool"
  | H.Ty_int width -> Some (int_width width)
  | H.Ty_float bits -> Some ("f" ^ string_of_int bits)
  | H.Ty_char -> Some "char"
  | H.Ty_str -> Some "str"
  | H.Ty_named path -> Some (display_path path)
  | H.Ty_optional inner -> prefix "?" inner
  | H.Ty_pointer inner -> prefix "*" inner
  | H.Ty_many_pointer inner -> prefix "[*]" inner
  | H.Ty_sentinel_pointer (sentinel, inner) ->
      prefix ("[*:" ^ Option.value sentinel ~default:"0" ^ "]") inner
  | H.Ty_slice (inner, is_const) ->
      prefix (if is_const then "[]const " else "[]") inner
  | H.Ty_array (length, inner) ->
      (* Known lengths render as written in the type: [3]i32. [_]
         only when the compiler itself has no length. *)
      prefix
        ("["
        ^ (match length with Some n -> string_of_int n | None -> "_")
        ^ "]")
        inner
  | H.Ty_vec (inner, lanes) ->
      Option.map
        (fun rendered -> "vec(" ^ rendered ^ ", " ^ string_of_int lanes ^ ")")
        (render_hir_ty inner)
  | H.Ty_tuple elems ->
      Option.map (fun parts -> "[" ^ String.concat ", " parts ^ "]") (all elems)
  | H.Ty_range inner ->
      Option.map (fun s -> "range(" ^ s ^ ")") (render_hir_ty inner)
  | H.Ty_record fields ->
      let rendered =
        List.fold_right
          (fun (name, field_ty, optional) acc ->
            match (render_hir_ty field_ty, acc) with
            | Some rendered, Some rest ->
                Some
                  ((name ^ (if optional then "?" else "") ^ ": " ^ rendered)
                  :: rest)
            | _ -> None)
          fields (Some [])
      in
      Option.map (fun parts -> "{ " ^ String.concat ", " parts ^ " }") rendered
  | H.Ty_fn fn -> (
      let params =
        List.fold_right
          (fun (name, param_ty, rest) acc ->
            (* A rest parameter binds a slice but is written with the
               element type: [...xs: i32], not [...xs: []const i32]. *)
            let param_ty =
              match (rest, param_ty) with
              | true, H.Ty_slice (elem, _) -> elem
              | _ -> param_ty
            in
            match (render_hir_ty param_ty, acc) with
            | Some rendered, Some parts ->
                Some
                  (((if rest then "..." else "")
                   ^ Option.value name ~default:"_"
                   ^ ": " ^ rendered)
                  :: parts)
            | _ -> None)
          fn.H.params (Some [])
      in
      match (params, render_hir_ty fn.H.ret) with
      | Some params, Some ret ->
          Some
            ("fn(" ^ String.concat ", " params
            ^ (if fn.H.variadic then ", ..." else "")
            ^ "): " ^ ret)
      | _ -> None)
  | H.Ty_union members -> Option.map (String.concat " | ") (all members)
  | H.Ty_error_union (inner, []) ->
      Option.map (fun s -> s ^ " | error") (render_hir_ty inner)
  | H.Ty_error_union (inner, errors) ->
      Option.map
        (fun s ->
          s ^ " | " ^ String.concat " | " (List.map display_path errors))
        (render_hir_ty inner)
  | H.Ty_error -> Some "error"
  | H.Ty_join_handle inner ->
      Option.map (fun s -> "thread.JoinHandle(" ^ s ^ ")") (render_hir_ty inner)
  | H.Ty_literal literal -> Some literal
  | H.Ty_null -> Some "null"
  | H.Ty_type -> Some "type"
  | H.Ty_module _ | H.Ty_invalid -> None
