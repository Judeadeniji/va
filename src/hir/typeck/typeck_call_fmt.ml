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
        match Name_res.lookup env head with
        | Some sym -> sym.sty = Hir.Ty_module "fmt"
        | None -> List.assoc_opt head ctx.import_aliases = Some "fmt"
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
        (* Backdrop first, like every blocking operation:
           fmt.write(bd, writer, template, args). *)
        match args with
        | _bd :: writer :: template :: rest -> (Some (writer, template), rest)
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
  (* Named captures {name} become extra named arguments so lowering can
     print the captured local; they are not written at the call site. *)
  let capture_names =
    match template_arg with
    | Some (_, template) -> (
        match template.Ast.arg_expr.edesc with
        | Ast.Expr_literal lit -> (
            match Typeck_fmt.decode_string_literal lit.ltext with
            | Some contents ->
                let names = ref [] in
                let n = String.length contents in
                let rec scan i =
                  if i < n then
                    if contents.[i] = '{' && i + 1 < n && contents.[i + 1] = '{'
                    then scan (i + 2)
                    else if contents.[i] = '{' then
                      match String.index_from_opt contents i '}' with
                      | Some j ->
                          let inner = String.sub contents (i + 1) (j - i - 1) in
                          let head =
                            match String.index_opt inner ':' with
                            | Some k -> String.sub inner 0 k
                            | None -> inner
                          in
                          if
                            head <> ""
                            && int_of_string_opt head = None
                            && not (List.mem head !names)
                          then names := head :: !names;
                          scan (j + 1)
                      | None -> ()
                    else scan (i + 1)
                in
                scan 0;
                List.rev !names
            | None -> [])
        | _ -> [])
    | None -> []
  in
  let hargs =
    hargs
    @ List.filter_map
        (fun name ->
          match Name_res.lookup env name with
          | Some sym ->
              Some
                {
                  Hir.aname = Some name;
                  aspread = false;
                  aexpr = mk sym.Name_res.sty (Hir.Expr_name [ name ]) span;
                  aspan = span;
                }
          | None -> None)
        capture_names
  in
  (match member with
  | "write" | "writeln" -> (
      match args with
      | bd :: writer :: _ -> (
          (match (List.hd hargs).Hir.aexpr.ety with
          | Hir.Ty_named [ "backdrop"; "Backdrop" ] -> ()
          | _ ->
              error ctx "E0310" bd.Ast.arg_span
                "fmt.write takes a `backdrop.Backdrop` as its first argument, \
                 for example `fmt.write(bd, &writer, \"hi {}\", [name])`; use \
                 `backdrop.root()` when nothing can cancel it, or \
                 `fmt.println` for uncancellable standard output");
          let writer_name =
            match writer.Ast.arg_expr.edesc with
            | Ast.Expr_name path -> Some (String.concat "." (path_names path))
            | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, member)
              ->
                Some (id.name ^ "." ^ member.name)
            | Ast.Expr_call ({ Ast.edesc = Ast.Expr_name path; _ }, _) ->
                Some (String.concat "." (path_names path) ^ "()")
            | Ast.Expr_call
                ( {
                    Ast.edesc =
                      Ast.Expr_field
                        ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, member);
                    _;
                  },
                  _ ) ->
                Some (id.name ^ "." ^ member.name ^ "()")
            | _ -> None
          in
          match writer_name with
          | Some
              ( "io.stdout" | "io.stderr" | "io.sink()" | "io.stdout()"
              | "io.stderr()" ) ->
              ()
          | _ -> (
              (* Any `io.Writer` value or `&writer` works: the
                 formatted text goes through its write function. *)
              match (List.nth hargs 1).Hir.aexpr.ety with
              | Hir.Ty_named [ "io"; "Writer" ]
              | Hir.Ty_pointer (Hir.Ty_named [ "io"; "Writer" ]) ->
                  ()
              | _ ->
                  error ctx "E0310" writer.Ast.arg_span
                    "fmt.write needs an `io.Writer` as its second argument, \
                     after the backdrop, for example `fmt.write(bd, \
                     io.stdout(), \"hi {}\", [name])` or `fmt.write(bd, \
                     &writer, \"hi {}\", [name])`"))
      | _ ->
          error ctx "E0310" span
            "fmt.write takes a backdrop, a writer, and a template, for example \
             `fmt.write(bd, &writer, \"hi {}\", [name])`")
  | _ -> ());
  (match template_arg with
  | Some (_, template) -> (
      match template.Ast.arg_expr.edesc with
      | Ast.Expr_literal _ -> ()
      | _ ->
          error ctx "E0310" template.Ast.arg_span
            "the fmt template must be a string literal, for example \
             `fmt.println(\"hello {}\", [name])`, so placeholders can be \
             checked")
  | None -> ());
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
    | "write" | "writeln" ->
        Hir.Ty_error_union
          (Hir.Ty_void, [ [ "io"; "IoError" ]; [ "backdrop"; "BackdropError" ] ])
    | _ -> Hir.Ty_error_union (Hir.Ty_void, [ [ "io"; "IoError" ] ])
  in
  let callee =
    mk
      (Hir.Ty_fn { Hir.params = []; ret; variadic = true; comptime_params = [] })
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
        error ctx "E0307" span "cannot convert str to a mutable []u8 slice";
        true
    | Hir.Ty_slice (Hir.Ty_int Hir.U8, _), Hir.Ty_str ->
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span
            "unchecked bytes-to-str conversion requires an unsafe block";
        true
    | Hir.Ty_pointer _, Hir.Ty_pointer _
    | Hir.Ty_many_pointer _, Hir.Ty_pointer _
    | Hir.Ty_pointer _, Hir.Ty_many_pointer _ ->
        if ctx.unsafe_depth = 0 then
          error ctx "E0400" span "pointer conversion requires an unsafe block";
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
     ^ Hir_pp.ty_to_string dst ^ "")
