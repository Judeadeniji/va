open Typeck_state
module Ast = Va_syntax.Ast

let path_string = String.concat "."

let int_width_of_name = function
  | "i8" -> Some Hir.I8
  | "i16" -> Some Hir.I16
  | "i32" -> Some Hir.I32
  | "i64" -> Some Hir.I64
  | "isize" -> Some Hir.Isize
  | "u8" -> Some Hir.U8
  | "u16" -> Some Hir.U16
  | "u32" -> Some Hir.U32
  | "u64" -> Some Hir.U64
  | "usize" -> Some Hir.Usize
  | _ -> None

let primitive_of_name = function
  | "void" -> Some Hir.Ty_void
  | "never" -> Some Hir.Ty_never
  | "bool" -> Some Hir.Ty_bool
  | "f32" -> Some (Hir.Ty_float 32)
  | "f64" -> Some (Hir.Ty_float 64)
  | "char" -> Some Hir.Ty_char
  | "str" -> Some Hir.Ty_str
  | "error" -> Some Hir.Ty_error
  | name -> Option.map (fun w -> Hir.Ty_int w) (int_width_of_name name)

let stdlib_modules =
  [
    "builtin";
    "mem";
    "heap";
    "collections";
    "string";
    "fmt";
    "io";
    "fs";
    "math";
    "os";
    "time";
    "thread";
    "sync";
    "backdrop";
    "testing";
    "debug";
    "sys";
  ]

let is_stdlib_module name = List.mem name stdlib_modules

let stdlib_error_enums =
  [
    [ "io"; "IoError" ];
    [ "mem"; "AllocError" ];
    [ "fs"; "FsError" ];
    [ "os"; "OsError" ];
    [ "thread"; "PanicError" ];
  ]

let struct_fields ctx = function
  | [ alias; name ] when List.mem_assoc alias ctx.import_aliases ->
      List.assoc_opt name ctx.imported_structs
  | [ name ] -> (
      match List.find_opt (fun (n, _, _) -> n = name) ctx.decls.structs with
      | Some (_, fields, _) -> Some fields
      | None -> List.assoc_opt name ctx.imported_structs)
  | _ -> None

let enum_variants ctx = function
  | [ name ] -> (
      match List.find_opt (fun (n, _, _, _) -> n = name) ctx.decls.enums with
      | Some (_, is_error, variants, _) -> Some (is_error, variants)
      | None ->
          Option.map
            (fun (_, is_error, variants, _) -> (is_error, variants))
            (List.find_opt (fun (n, _, _, _) -> n = name) ctx.imported_enums))
  | [ alias; name ] when List.mem_assoc alias ctx.import_aliases ->
      Option.map
        (fun (_, is_error, variants, _) -> (is_error, variants))
        (List.find_opt (fun (n, _, _, _) -> n = name) ctx.imported_enums)
  | _ -> None

let is_error_ty ctx = function
  | Hir.Ty_error -> true
  | Hir.Ty_named path -> (
      List.mem path stdlib_error_enums
      ||
      match enum_variants ctx path with
      | Some (true, _) -> true
      | Some (false, _) | None -> false)
  | Hir.Ty_void | Hir.Ty_never | Hir.Ty_bool | Hir.Ty_int _ | Hir.Ty_float _
  | Hir.Ty_char | Hir.Ty_str | Hir.Ty_optional _ | Hir.Ty_pointer _
  | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
  | Hir.Ty_fn _ | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_join_handle _
  | Hir.Ty_literal _ | Hir.Ty_null | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_invalid ->
      false

let rec resolve_ty ctx (ty : Ast.ty) : Hir.ty = resolve_ty_seen ctx [] ty

and resolve_ty_seen ctx seen (ty : Ast.ty) : Hir.ty =
  match ty.tdesc with
  | Ast.Ty_name path -> (
      let names = List.map (fun (id : Ast.ident) -> id.name) path in
      match names with
      | [ name ] -> (
          match primitive_of_name name with
          | Some t -> t
          | None -> (
              match List.assoc_opt name ctx.decls.aliases with
              | Some alias_ty ->
                  if List.mem name seen then (
                    error ctx "E0320" ty.tspan
                      ("cyclic type alias `" ^ name ^ "`");
                    Hir.Ty_invalid)
                  else resolve_ty_seen ctx (name :: seen) alias_ty
              | None ->
                  if
                    List.exists (fun (n, _, _) -> n = name) ctx.decls.structs
                    || List.exists
                         (fun (n, _, _, _) -> n = name)
                         ctx.decls.enums
                    || List.mem_assoc name ctx.imported_structs
                  then Hir.Ty_named names
                  else (
                    error ctx "E0320" ty.tspan ("unknown type `" ^ name ^ "`");
                    Hir.Ty_named names)))
      | [ "thread"; "JoinHandle" ] ->
          error ctx "E0319" ty.tspan
            "thread.JoinHandle requires a type argument: thread.JoinHandle(T)";
          Hir.Ty_invalid
      | [ alias; type_name ]
        when List.mem_assoc alias ctx.import_aliases
             && not (is_stdlib_module alias) -> (
          (* Imported type identity is the bare nominal type, matching
             the defining module's own HIR. A local type with the same
             name would collide, so that is an error rather than a
             silent conflation. *)
          let local_clash =
            List.exists (fun (n, _, _) -> n = type_name) ctx.decls.structs
            || List.exists (fun (n, _, _, _) -> n = type_name) ctx.decls.enums
          in
          if local_clash then (
            error ctx "E0201" ty.tspan
              ("type `" ^ type_name
             ^ "` is defined in this file and also imported from `" ^ alias
             ^ "`, so the name is ambiguous. Rename one of them");
            Hir.Ty_named [ type_name ])
          else if List.mem_assoc type_name ctx.imported_structs then
            Hir.Ty_named [ type_name ]
          else
            match
              List.find_opt
                (fun (n, _, _, _) -> n = type_name)
                ctx.imported_enums
            with
            | Some (_, _, _, Hir.Private) ->
                error ctx "E0202" ty.tspan
                  ("type `" ^ type_name ^ "` is private to module `" ^ alias
                 ^ "`. Mark it `pub` there if it should be shared");
                Hir.Ty_named [ type_name ]
            | Some _ -> Hir.Ty_named [ type_name ]
            | None -> (
                match
                  List.find_opt
                    (fun (n, _, _) -> n = type_name)
                    ctx.imported_aliases
                with
                | Some (_, _, Hir.Private) ->
                    error ctx "E0202" ty.tspan
                      ("type `" ^ type_name ^ "` is private to module `" ^ alias
                     ^ "`. Mark it `pub` there if it should be shared");
                    Hir.Ty_invalid
                | Some (_, target_ty, _) -> target_ty
                | None ->
                    error ctx "E0320" ty.tspan
                      ("module `" ^ alias ^ "` has no type `" ^ type_name
                     ^ "`. Check the spelling, or define it in that module");
                    Hir.Ty_named [ type_name ]))
      | _ -> Hir.Ty_named names)
  | Ast.Ty_error -> Hir.Ty_error
  | Ast.Ty_optional t -> Hir.Ty_optional (resolve_ty_seen ctx seen t)
  | Ast.Ty_pointer t -> Hir.Ty_pointer (resolve_ty_seen ctx seen t)
  | Ast.Ty_many_pointer t -> Hir.Ty_many_pointer (resolve_ty_seen ctx seen t)
  | Ast.Ty_sentinel_pointer (sentinel, t) ->
      Hir.Ty_sentinel_pointer
        ( Option.map
            (fun (e : Ast.expr) ->
              match e.edesc with Ast.Expr_literal lit -> lit.ltext | _ -> "?")
            sentinel,
          resolve_ty_seen ctx seen t )
  | Ast.Ty_slice t -> Hir.Ty_slice (resolve_ty_seen ctx seen t, false)
  | Ast.Ty_array (len, t) ->
      let n =
        match
          Typeck_comptime.eval_int ~consts:ctx.comptime_consts
            ~fns:ctx.comptime_fns len
        with
        | Some v when v >= 0L && v <= 100000000L -> Some (Int64.to_int v)
        | _ ->
            (* Length from a comptime parameter is substituted when the
               function is specialized for each call-site value. *)
            let from_param =
              match len.Ast.edesc with
              | Ast.Expr_name [ id ] ->
                  List.mem id.name ctx.current_comptime_params
              | _ -> false
            in
            if not from_param then
              error ctx "E0318" len.espan
                "array length must be a compile-time constant";
            None
      in
      Hir.Ty_array (n, resolve_ty_seen ctx seen t)
  | Ast.Ty_tuple ts -> Hir.Ty_tuple (List.map (resolve_ty_seen ctx seen) ts)
  | Ast.Ty_record fields ->
      (* Anonymous record identity is field-set based: canonicalize
         field order so {a, b} and {b, a} are the same type/layout. *)
      Hir.Ty_record
        (List.sort
           (fun (a, _, _) (b, _, _) -> String.compare a b)
           (List.map
              (fun f ->
                let hf = resolve_field ctx f in
                (hf.Hir.fname, hf.Hir.fty, hf.Hir.foptional))
              fields))
  | Ast.Ty_fn sig_ -> Hir.Ty_fn (fn_ty_of_sig ctx sig_)
  | Ast.Ty_union members ->
      let resolved = List.map (resolve_ty_seen ctx seen) members in
      classify_union ctx ty.tspan resolved
  | Ast.Ty_literal lit -> Hir.Ty_literal lit.ltext
  | Ast.Ty_null -> Hir.Ty_null
  | Ast.Ty_applied (path, args) -> (
      let names = List.map (fun (id : Ast.ident) -> id.name) path in
      match (names, args) with
      | [ "thread"; "JoinHandle" ], [ arg ] ->
          Hir.Ty_join_handle (resolve_ty_seen ctx seen arg)
      | [ "thread"; "JoinHandle" ], _ ->
          error ctx "E0319" ty.tspan
            "thread.JoinHandle takes exactly one type argument";
          Hir.Ty_invalid
      | _ ->
          error ctx "E0321" ty.tspan
            ("applied type `" ^ path_string names
           ^ "(...)` is not a builtin parameterized type; user generics do not \
              exist in v0");
          Hir.Ty_invalid)
  | Ast.Ty_invalid -> Hir.Ty_invalid

and classify_union ctx span members =
  let errors, successes = List.partition (fun t -> is_error_ty ctx t) members in
  match (successes, errors) with
  | [ success ], _ :: _ ->
      let set =
        List.concat_map
          (function
            | Hir.Ty_error -> [] | Hir.Ty_named path -> [ path ] | _ -> [])
          errors
      in
      let universal = List.exists (fun t -> t = Hir.Ty_error) errors in
      Hir.Ty_error_union (success, if universal then [] else set)
  | _, [] -> Hir.Ty_union (dedup_tys members)
  | _ ->
      error ctx "E0300" span
        "error union must have exactly one success type: T | E";
      Hir.Ty_union (dedup_tys members)

and dedup_tys tys =
  List.fold_left
    (fun acc t -> if List.exists (ty_equal t) acc then acc else acc @ [ t ])
    [] tys

and resolve_field ctx (f : Ast.field) : Hir.field =
  let base = resolve_ty ctx f.fty in
  let fty =
    if f.foptional then
      match base with Hir.Ty_optional _ -> base | t -> Hir.Ty_optional t
    else base
  in
  {
    Hir.fname = f.fname.name;
    fvis =
      (match f.fvis with
      | Ast.Private -> Hir.Private
      | Ast.Pub -> Hir.Pub
      | Ast.Pub_package -> Hir.Pub_package);
    fty;
    foptional = f.foptional;
    fspan = f.fspan;
  }

and resolve_param ctx (p : Ast.param) : Hir.param =
  let pname, pty =
    match p.pdesc with
    | Ast.Param_name id ->
        ( Some id.name,
          match p.pty with
          | Some t -> resolve_ty ctx t
          | None ->
              error ctx "E0320" p.pspan
                ("parameter `" ^ id.name ^ "` needs a type annotation");
              Hir.Ty_invalid )
    | Ast.Param_pattern pat ->
        ( None,
          match p.pty with
          | Some t -> resolve_ty ctx t
          | None ->
              error ctx "E0320" p.pspan
                "destructuring parameter needs a type annotation";
              ignore pat;
              Hir.Ty_invalid )
    | Ast.Param_variadic -> (None, Hir.Ty_invalid)
  in
  let pty = if p.prest then Hir.Ty_slice (pty, true) else pty in
  {
    Hir.pname;
    ppattern = None;
    pty;
    prest = p.prest;
    pcomptime = p.pcomptime;
    pspan = p.pspan;
  }

and fn_ty_of_sig ctx (sig_ : Ast.fn_sig) : Hir.fn_ty =
  let params =
    List.filter_map
      (fun (p : Ast.param) ->
        match p.pdesc with
        | Ast.Param_variadic -> None
        | Ast.Param_name _ | Ast.Param_pattern _ ->
            let hp = resolve_param ctx p in
            Some (hp.Hir.pname, hp.Hir.pty, hp.Hir.prest))
      sig_.params
  in
  let variadic =
    List.exists
      (fun (p : Ast.param) -> p.pdesc = Ast.Param_variadic)
      sig_.params
  in
  let ret =
    match sig_.ret with Some t -> resolve_ty ctx t | None -> Hir.Ty_void
  in
  let comptime_params =
    List.filter_map
      (fun (p : Ast.param) ->
        match (p.pcomptime, p.pdesc) with
        | true, Ast.Param_name id -> Some id.name
        | _ -> None)
      sig_.params
  in
  { Hir.params; ret; variadic; comptime_params }

and ty_equal a b =
  match (a, b) with
  | Hir.Ty_void, Hir.Ty_void
  | Hir.Ty_never, Hir.Ty_never
  | Hir.Ty_bool, Hir.Ty_bool
  | Hir.Ty_char, Hir.Ty_char
  | Hir.Ty_str, Hir.Ty_str
  | Hir.Ty_error, Hir.Ty_error
  | Hir.Ty_null, Hir.Ty_null
  | Hir.Ty_type, Hir.Ty_type
  | Hir.Ty_invalid, Hir.Ty_invalid ->
      true
  | Hir.Ty_int x, Hir.Ty_int y -> x = y
  | Hir.Ty_float x, Hir.Ty_float y -> x = y
  | Hir.Ty_named x, Hir.Ty_named y -> x = y
  | Hir.Ty_optional x, Hir.Ty_optional y -> ty_equal x y
  | Hir.Ty_pointer x, Hir.Ty_pointer y -> ty_equal x y
  | Hir.Ty_many_pointer x, Hir.Ty_many_pointer y -> ty_equal x y
  | Hir.Ty_sentinel_pointer (s1, x), Hir.Ty_sentinel_pointer (s2, y) ->
      s1 = s2 && ty_equal x y
  | Hir.Ty_slice (x, c1), Hir.Ty_slice (y, c2) -> c1 = c2 && ty_equal x y
  | Hir.Ty_array (n1, x), Hir.Ty_array (n2, y) -> n1 = n2 && ty_equal x y
  | Hir.Ty_tuple xs, Hir.Ty_tuple ys ->
      List.length xs = List.length ys && List.for_all2 ty_equal xs ys
  | Hir.Ty_record xs, Hir.Ty_record ys ->
      List.length xs = List.length ys
      && List.for_all2
           (fun (n1, t1, o1) (n2, t2, o2) ->
             n1 = n2 && o1 = o2 && ty_equal t1 t2)
           xs ys
  | Hir.Ty_fn x, Hir.Ty_fn y ->
      x.Hir.variadic = y.Hir.variadic
      && ty_equal x.Hir.ret y.Hir.ret
      && List.length x.Hir.params = List.length y.Hir.params
      && List.for_all2
           (fun (_, t1, r1) (_, t2, r2) -> r1 = r2 && ty_equal t1 t2)
           x.Hir.params y.Hir.params
  | Hir.Ty_union xs, Hir.Ty_union ys ->
      List.length xs = List.length ys
      && List.for_all (fun x -> List.exists (ty_equal x) ys) xs
  | Hir.Ty_error_union (x, e1), Hir.Ty_error_union (y, e2) ->
      ty_equal x y && e1 = e2
  | Hir.Ty_join_handle x, Hir.Ty_join_handle y -> ty_equal x y
  | Hir.Ty_literal x, Hir.Ty_literal y -> x = y
  | Hir.Ty_module x, Hir.Ty_module y -> x = y
  | _ -> false

and int_literal_value text =
  let clean = String.concat "" (String.split_on_char '_' text) in
  let neg, body =
    if String.length clean > 0 && clean.[0] = '-' then
      (true, String.sub clean 1 (String.length clean - 1))
    else (false, clean)
  in
  let parsed =
    try
      if
        String.length body > 2
        && body.[0] = '0'
        && (body.[1] = 'x' || body.[1] = 'X')
      then
        Some
          (Int64.of_string ("0x" ^ String.sub body 2 (String.length body - 2)))
      else if String.length body > 2 && body.[0] = '0' && body.[1] = 'o' then
        Some
          (Int64.of_string ("0o" ^ String.sub body 2 (String.length body - 2)))
      else if String.length body > 2 && body.[0] = '0' && body.[1] = 'b' then
        Some
          (Int64.of_string ("0b" ^ String.sub body 2 (String.length body - 2)))
      else Some (Int64.of_string body)
    with Failure _ -> None
  in
  Option.map (fun v -> if neg then Int64.neg v else v) parsed

(* Decimal magnitude of an integer literal as a digit string, so u64/usize
   literals above Int64.max_int and the i64 minimum magnitude check
   correctly (D-TYP-1). Returns (negative, magnitude) with no leading
   zeroes, or None for non-integer text. *)
let int_literal_magnitude text =
  let clean = String.concat "" (String.split_on_char '_' text) in
  let neg, body =
    if String.length clean > 0 && clean.[0] = '-' then
      (true, String.sub clean 1 (String.length clean - 1))
    else (false, clean)
  in
  let radix, digits =
    if
      String.length body > 2
      && body.[0] = '0'
      && (body.[1] = 'x' || body.[1] = 'X')
    then (16, String.sub body 2 (String.length body - 2))
    else if String.length body > 2 && body.[0] = '0' && body.[1] = 'o' then
      (8, String.sub body 2 (String.length body - 2))
    else if String.length body > 2 && body.[0] = '0' && body.[1] = 'b' then
      (2, String.sub body 2 (String.length body - 2))
    else (10, body)
  in
  let digit_value c =
    match c with
    | '0' .. '9' -> Some (Char.code c - Char.code '0')
    | 'a' .. 'f' -> Some (Char.code c - Char.code 'a' + 10)
    | 'A' .. 'F' -> Some (Char.code c - Char.code 'A' + 10)
    | _ -> None
  in
  if digits = "" then None
  else
    (* Little-endian decimal digits, multiply-add per input digit. *)
    let acc = ref [ 0 ] in
    let ok = ref true in
    String.iter
      (fun c ->
        match digit_value c with
        | Some d when d < radix ->
            let carry = ref d in
            acc :=
              List.map
                (fun digit ->
                  let v = (digit * radix) + !carry in
                  carry := v / 10;
                  v mod 10)
                !acc;
            while !carry > 0 do
              acc := !acc @ [ !carry mod 10 ];
              carry := !carry / 10
            done
        | _ -> ok := false)
      digits;
    if not !ok then None
    else
      let magnitude =
        List.rev !acc
        |> List.map (fun d -> String.make 1 (Char.chr (Char.code '0' + d)))
        |> String.concat ""
      in
      let rec strip s =
        if String.length s > 1 && s.[0] = '0' then
          strip (String.sub s 1 (String.length s - 1))
        else s
      in
      Some (neg, strip magnitude)

let int_literal_fits text width =
  match int_literal_magnitude text with
  | None -> false
  | Some (neg, magnitude) ->
      let limit =
        match (width, neg) with
        | Hir.I8, true -> "128"
        | Hir.I8, false -> "127"
        | Hir.I16, true -> "32768"
        | Hir.I16, false -> "32767"
        | Hir.I32, true -> "2147483648"
        | Hir.I32, false -> "2147483647"
        | (Hir.I64 | Hir.Isize), true -> "9223372036854775808"
        | (Hir.I64 | Hir.Isize), false -> "9223372036854775807"
        | Hir.U8, _ -> "255"
        | Hir.U16, _ -> "65535"
        | Hir.U32, _ -> "4294967295"
        | (Hir.U64 | Hir.Usize), _ -> "18446744073709551615"
      in
      let unsigned_width =
        match width with
        | Hir.U8 | Hir.U16 | Hir.U32 | Hir.U64 | Hir.Usize -> true
        | Hir.I8 | Hir.I16 | Hir.I32 | Hir.I64 | Hir.Isize -> false
      in
      if neg && unsigned_width && magnitude <> "0" then false
      else
        String.length magnitude < String.length limit
        || (String.length magnitude = String.length limit && magnitude <= limit)

let literal_base_ty text =
  if text = "true" || text = "false" then Some Hir.Ty_bool
  else if String.length text > 0 && text.[0] = '"' then Some Hir.Ty_str
  else if String.length text > 0 && text.[0] = '\'' then Some Hir.Ty_char
  else if int_literal_magnitude text <> None then Some (Hir.Ty_int Hir.I32)
  else None

let is_int = function Hir.Ty_int _ -> true | _ -> false
let is_float = function Hir.Ty_float _ -> true | _ -> false
let is_numeric t = is_int t || is_float t

let error_set_of = function
  | Hir.Ty_error_union (_, set) -> Some set
  | _ -> None

let rec assignable ctx src dst =
  if ty_equal src dst then true
  else
    match (src, dst) with
    | Hir.Ty_never, _ -> true
    | _, Hir.Ty_invalid -> true
    | Hir.Ty_invalid, _ -> true
    | Hir.Ty_null, Hir.Ty_optional _ -> true
    | Hir.Ty_null, Hir.Ty_union members ->
        List.exists (fun m -> assignable ctx src m) members
    | Hir.Ty_optional inner, Hir.Ty_optional inner2 ->
        assignable ctx inner inner2
    | _, Hir.Ty_optional inner -> assignable ctx src inner
    | Hir.Ty_literal text, Hir.Ty_literal text2 -> text = text2
    | Hir.Ty_literal text, Hir.Ty_union members -> (
        List.exists
          (function Hir.Ty_literal t -> t = text | _ -> false)
          members
        ||
        match literal_base_ty text with
        | Some base -> assignable ctx base dst
        | None -> false)
    | Hir.Ty_literal text, _ -> (
        match literal_base_ty text with
        | Some base -> assignable ctx base dst
        | None -> false)
    | _, Hir.Ty_union members ->
        List.exists (fun m -> assignable ctx src m) members
    | Hir.Ty_union members, _ ->
        List.for_all (fun m -> assignable ctx m dst) members
    | Hir.Ty_error_union (success, set), Hir.Ty_error_union (success2, set2) ->
        assignable ctx success success2
        && (set2 = [] || List.for_all (fun e -> List.mem e set2) set)
    | _, Hir.Ty_error_union (success, set) -> (
        assignable ctx src success
        || is_error_ty ctx src
           &&
           match src with
           | Hir.Ty_error -> set = []
           | Hir.Ty_named path -> set = [] || List.mem path set
           | _ -> false)
    | Hir.Ty_slice (elem, false), Hir.Ty_slice (elem2, true) ->
        ty_equal elem elem2
    | Hir.Ty_array (_, elem), Hir.Ty_slice (elem2, _) -> ty_equal elem elem2
    | Hir.Ty_str, Hir.Ty_slice (Hir.Ty_int Hir.U8, true) -> true
    | Hir.Ty_named path, Hir.Ty_error -> is_error_ty ctx (Hir.Ty_named path)
    | _ -> false

let rec unify ctx a b =
  if ty_equal a b then Some a
  else if a = Hir.Ty_never then Some b
  else if b = Hir.Ty_never then Some a
  else if assignable ctx a b then Some b
  else if assignable ctx b a then Some a
  else
    match (a, b) with
    | Hir.Ty_error_union (s1, e1), Hir.Ty_error_union (s2, e2) -> (
        match unify ctx s1 s2 with
        | Some s ->
            let set =
              if e1 = [] || e2 = [] then []
              else e1 @ List.filter (fun e -> not (List.mem e e1)) e2
            in
            Some (Hir.Ty_error_union (s, set))
        | None -> None)
    | Hir.Ty_optional x, Hir.Ty_optional y ->
        Option.map (fun t -> Hir.Ty_optional t) (unify ctx x y)
    | Hir.Ty_null, Hir.Ty_optional _ -> Some b
    | Hir.Ty_optional _, Hir.Ty_null -> Some a
    | Hir.Ty_null, t -> Some (Hir.Ty_optional t)
    | t, Hir.Ty_null -> Some (Hir.Ty_optional t)
    | Hir.Ty_optional x, t ->
        Option.map (fun u -> Hir.Ty_optional u) (unify ctx x t)
    | t, Hir.Ty_optional y ->
        Option.map (fun u -> Hir.Ty_optional u) (unify ctx t y)
    | Hir.Ty_error, Hir.Ty_error_union (success, _) ->
        Some (Hir.Ty_error_union (success, []))
    | Hir.Ty_error_union (success, _), Hir.Ty_error ->
        Some (Hir.Ty_error_union (success, []))
    | Hir.Ty_error, t -> Some (Hir.Ty_error_union (t, []))
    | t, Hir.Ty_error -> Some (Hir.Ty_error_union (t, []))
    | Hir.Ty_named path, t
      when is_error_ty ctx (Hir.Ty_named path)
           &&
           match t with
           | Hir.Ty_error_union _ | Hir.Ty_error -> false
           | _ -> true ->
        Some (Hir.Ty_error_union (t, [ path ]))
    | t, Hir.Ty_named path
      when is_error_ty ctx (Hir.Ty_named path)
           &&
           match t with
           | Hir.Ty_error_union _ | Hir.Ty_error -> false
           | _ -> true ->
        Some (Hir.Ty_error_union (t, [ path ]))
    | Hir.Ty_tuple xs, Hir.Ty_tuple ys when List.length xs = List.length ys ->
        let rec go acc = function
          | [], [] -> Some (Hir.Ty_tuple (List.rev acc))
          | x :: xr, y :: yr -> (
              match unify ctx x y with
              | Some u -> go (u :: acc) (xr, yr)
              | None -> None)
          | _ -> None
        in
        go [] (xs, ys)
    | _ -> None

let builtin_member_ty = Typeck_stdlib.builtin_member_ty
let module_member_ty = Typeck_stdlib.module_member_ty
let method_ty ctx ty name = Typeck_stdlib.method_ty ~struct_fields ctx ty name

let rec zero_initializable = function
  | Hir.Ty_pointer _ | Hir.Ty_many_pointer _ | Hir.Ty_sentinel_pointer _
  | Hir.Ty_fn _ | Hir.Ty_join_handle _ | Hir.Ty_module _ | Hir.Ty_type
  | Hir.Ty_never ->
      false
  | Hir.Ty_optional _ | Hir.Ty_void | Hir.Ty_bool | Hir.Ty_int _
  | Hir.Ty_float _ | Hir.Ty_char | Hir.Ty_str | Hir.Ty_named _ | Hir.Ty_slice _
  | Hir.Ty_array _ | Hir.Ty_tuple _ | Hir.Ty_range _ | Hir.Ty_record _
  | Hir.Ty_union _ | Hir.Ty_error_union _ | Hir.Ty_error | Hir.Ty_literal _
  | Hir.Ty_null | Hir.Ty_invalid ->
      true
