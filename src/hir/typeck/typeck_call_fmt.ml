open Typeck_state
module Ast = Va_syntax.Ast
module T = Typeck_types

let mk ety edesc espan : Hir.expr = { Hir.ety; edesc; espan }
let path_names path = List.map (fun (id : Ast.ident) -> id.name) path

let is_fmt_callee ctx env (callee : Ast.expr) =
  let names =
    match callee.edesc with
    | Ast.Expr_name path -> Some (path_names path)
    | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, member) ->
        Some [ id.name; member.name ]
    | _ -> None
  in
  match names with
  | Some [ head; member ] ->
      let is_fmt =
        head = "fmt"
        ||
        match Name_res.lookup env head with
        | Some sym -> sym.sty = Hir.Ty_module "fmt"
        | None -> false
      in
      if
        is_fmt
        && List.mem member
             [
               "print";
               "println";
               "eprint";
               "eprintln";
               "write";
               "writeln";
               "buf_print";
               "frame_print";
               "alloc_print";
             ]
      then Some member
      else None
  | _ -> None

let check_fmt checker ctx env member args span ~check_expr =
  let template_arg, rest_args =
    match member with
    | "write" | "writeln" -> (
        match args with
        | writer :: template :: rest -> (Some (writer, template), rest)
        | _ -> (None, args))
    | "buf_print" | "alloc_print" -> (
        match args with
        | first :: template :: rest -> (Some (first, template), rest)
        | _ -> (None, args))
    | _ -> (
        match args with
        | template :: rest -> (Some (template, template), rest)
        | [] -> (None, []))
  in
  let hargs =
    List.map
      (fun (a : Ast.arg) ->
        {
          Hir.aname = Option.map (fun id -> id.Ast.name) a.arg_name;
          aspread = a.arg_spread;
          aexpr = check_expr ctx env ~expected:None a.arg_expr;
          aspan = a.arg_span;
        })
      args
  in
  ignore checker;
  (match template_arg with
  | None ->
      error ctx "E0310" span ("fmt." ^ member ^ " needs a template argument")
  | Some (_, template) -> (
      match template.Ast.arg_expr.edesc with
      | Ast.Expr_literal lit -> (
          match Typeck_fmt.decode_string_literal lit.ltext with
          | Some contents ->
              let positional =
                match rest_args with
                | [
                 { Ast.arg_expr = { Ast.edesc = Ast.Expr_list elems; _ }; _ };
                ] ->
                    List.map
                      (fun e -> (check_expr ctx env ~expected:None e).ety)
                      elems
                | _ ->
                    List.map
                      (fun (a : Ast.arg) ->
                        (check_expr ctx env ~expected:None a.arg_expr).ety)
                      rest_args
              in
              Typeck_fmt.validate ctx template.arg_span ~template:contents
                ~positional ~named:(fun name ->
                  Option.map
                    (fun sym -> sym.Name_res.sty)
                    (Name_res.lookup env name))
          | None -> ())
      | _ -> ()));
  let ret =
    match member with
    | "frame_print" -> Hir.Ty_str
    | "buf_print" -> Hir.Ty_error_union (Hir.Ty_str, [ [ "mem"; "AllocError" ] ])
    | "alloc_print" ->
        Hir.Ty_error_union
          (Hir.Ty_named [ "collections"; "String" ], [ [ "mem"; "AllocError" ] ])
    | _ -> Hir.Ty_error_union (Hir.Ty_void, [ [ "io"; "IoError" ] ])
  in
  let callee =
    mk
      (Hir.Ty_fn { Hir.params = []; ret; variadic = true })
      (Hir.Expr_name [ "fmt"; member ])
      span
  in
  mk ret (Hir.Expr_call (Hir.Call_fmt, callee, hargs)) span

let conversion_target ctx env (callee : Ast.expr) =
  match callee.edesc with
  | Ast.Expr_type ty -> Some (T.resolve_ty ctx ty)
  | Ast.Expr_name [ id ]
    when match Name_res.lookup env id.name with
         | Some { Name_res.sty = Hir.Ty_fn _; _ } -> false
         | _ -> true -> (
      match
        List.find_opt
          (fun name -> name = id.name)
          [
            "i8";
            "i16";
            "i32";
            "i64";
            "isize";
            "u8";
            "u16";
            "u32";
            "u64";
            "usize";
            "f32";
            "f64";
            "bool";
            "char";
            "str";
          ]
      with
      | Some _ ->
          Some
            (T.resolve_ty ctx
               { Ast.tdesc = Ast.Ty_name [ id ]; tspan = callee.espan })
      | None ->
          if
            List.exists (fun (n, _, _) -> n = id.name) ctx.decls.structs
            || List.exists (fun (n, _, _, _) -> n = id.name) ctx.decls.enums
            || List.mem_assoc id.name ctx.decls.aliases
          then
            Some
              (T.resolve_ty ctx
                 { Ast.tdesc = Ast.Ty_name [ id ]; tspan = callee.espan })
          else None)
  | _ -> None

let conversion_ok ctx span src dst =
  let ok =
    T.assignable ctx src dst
    || (T.is_numeric src && T.is_numeric dst)
    || (src = Hir.Ty_bool && T.is_int dst)
    || (T.is_int src && dst = Hir.Ty_bool)
    || (src = Hir.Ty_char && T.is_int dst)
    || (T.is_int src && dst = Hir.Ty_char)
    ||
    match (src, dst) with
    | Hir.Ty_str, Hir.Ty_slice (Hir.Ty_int Hir.U8, true) -> true
    | Hir.Ty_str, Hir.Ty_slice (Hir.Ty_int Hir.U8, false) ->
        (* D-TYP-7: str is immutable; a mutable byte view would alias
           read-only storage. *)
        error ctx "E0307" span
          "cannot convert str to a mutable []u8 slice (D-TYP-6/D-TYP-7)";
        true
    | Hir.Ty_slice (Hir.Ty_int Hir.U8, _), Hir.Ty_str ->
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span
            "unchecked bytes-to-str conversion requires an unsafe block \
             (D-SAF-12)";
        true
    | Hir.Ty_pointer _, Hir.Ty_pointer _
    | Hir.Ty_many_pointer _, Hir.Ty_pointer _
    | Hir.Ty_pointer _, Hir.Ty_many_pointer _ ->
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span
            "pointer conversion requires an unsafe block (D-SAF-12)";
        true
    | Hir.Ty_named _, Hir.Ty_int _ -> true
    | Hir.Ty_int _, Hir.Ty_named _ -> true
    | Hir.Ty_slice _, Hir.Ty_many_pointer _ -> true
    | Hir.Ty_array _, Hir.Ty_slice _ -> true
    | _ -> false
  in
  if not ok then
    error ctx "E0317" span
      ("cannot convert " ^ Hir_pp.ty_to_string src ^ " to "
     ^ Hir_pp.ty_to_string dst ^ " (D-TYP-12)")
