open Va_base

let target_of_config (config : Cli.config) =
  let base =
    match config.target with Some target -> target | None -> Target.default
  in
  { base with mode = config.mode; freestanding = config.freestanding }

let format_diagnostics ?(config : Cli.config option) ?(file = "<input>")
    ?(source = "") diags =
  let diags =
    List.sort_uniq
      (fun a b ->
        compare
          ( a.Diagnostic.span.Span.start_off,
            a.Diagnostic.code,
            a.Diagnostic.message )
          ( b.Diagnostic.span.Span.start_off,
            b.Diagnostic.code,
            b.Diagnostic.message ))
      diags
  in
  let limit = match config with Some c -> c.Cli.error_limit | None -> 20 in
  (* Warnings do not count toward the error limit (D-DIA-7). *)
  let errors =
    List.filter (fun d -> d.Diagnostic.severity = Diagnostic.Error) diags
  in
  let shown, truncated =
    if limit <= 0 || List.length errors <= limit then (diags, false)
    else
      let kept = ref 0 in
      ( List.filter
          (fun d ->
            if d.Diagnostic.severity <> Diagnostic.Error then true
            else (
              incr kept;
              !kept <= limit))
          diags,
        true )
  in
  let render d =
    match config with
    | Some { Cli.message_format = `Json; _ } ->
        Diagnostic.render_json ~file ~source d
    | _ -> Diagnostic.render_human ~file ~source d
  in
  let body = String.concat "\n" (List.map render shown) in
  let use_color =
    match config with
    | Some { Cli.color = `Always; Cli.message_format = `Human; _ } -> true
    | Some { Cli.color = `Auto; Cli.message_format = `Human; _ } ->
        Sys.getenv_opt "NO_COLOR" = None
        && (Sys.getenv_opt "CLICOLOR_FORCE" <> None || Unix.isatty Unix.stderr)
    | _ -> false
  in
  let body = if use_color then "\027[31m" ^ body ^ "\027[0m" else body in
  if truncated then
    body
    ^ Printf.sprintf
        "\naborting due to %d errors; pass --error-limit=0 to show all"
        (List.length errors)
  else body

let warning_name_of_code = function
  | "W0001" -> Some "unused"
  | "W0503" -> Some "unreachable"
  | _ -> None

let apply_warning_policy (config : Cli.config option) diags =
  let warn = match config with Some c -> c.Cli.warn | None -> [] in
  let disabled name =
    List.mem ("no-" ^ name) warn || List.mem ("Wno-" ^ name) warn
  in
  let kept =
    List.filter
      (fun d ->
        match warning_name_of_code d.Diagnostic.code with
        | Some name -> not (disabled name)
        | None -> true)
      diags
  in
  let promoted =
    List.mem "error" warn
    && List.exists (fun d -> d.Diagnostic.severity = Diagnostic.Warning) kept
  in
  (kept, promoted)

(* Unused declaration warnings (D-DIA-6): parameters, private constants,
   private functions, and imports never referenced in the file.
   #[allow(unused)] on the item suppresses. *)
let unused_warnings target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  let module Ast = Va_syntax.Ast in
  let refs = ref [] in
  let add_ref (id : Ast.ident) = refs := (id.name, id.nspan) :: !refs in
  let rec walk_expr (e : Ast.expr) =
    (match e.edesc with
    | Ast.Expr_name ids -> List.iter add_ref ids
    | Ast.Expr_record (Some ids, _) -> List.iter add_ref ids
    | _ -> ());
    walk_desc e.edesc
  and walk_desc = function
    | Ast.Expr_binary (_, a, b) ->
        walk_expr a;
        walk_expr b
    | Ast.Expr_unary (_, a) -> walk_expr a
    | Ast.Expr_call (callee, args) ->
        walk_expr callee;
        List.iter (fun (a : Ast.arg) -> walk_expr a.arg_expr) args
    | Ast.Expr_block blk | Ast.Expr_comptime blk | Ast.Expr_unsafe blk ->
        walk_block blk
    | Ast.Expr_if ife -> (
        walk_expr ife.if_cond;
        walk_block ife.if_then;
        match ife.if_else with
        | Some (Ast.Else_block b) -> walk_block b
        | Some (Ast.Else_if e) -> walk_expr e
        | None -> ())
    | Ast.Expr_switch (scrut, arms) ->
        walk_expr scrut;
        List.iter
          (fun (arm : Ast.arm) ->
            Option.iter walk_expr arm.arm_guard;
            walk_block arm.arm_body)
          arms
    | Ast.Expr_while (_, cond, _, body) ->
        walk_expr cond;
        walk_block body
    | Ast.Expr_closure (_, body) -> walk_block body
    | Ast.Expr_list elems -> List.iter walk_expr elems
    | Ast.Expr_record (_, fields) ->
        List.iter (fun (_, e) -> walk_expr e) fields
    | Ast.Expr_field (base, field) ->
        add_ref field;
        walk_expr base
    | Ast.Expr_index (base, index) ->
        walk_expr base;
        walk_expr index
    | Ast.Expr_slice (base, lo, hi, _) ->
        walk_expr base;
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | Ast.Expr_range (lo, hi, _) ->
        Option.iter walk_expr lo;
        Option.iter walk_expr hi
    | Ast.Expr_propagate e | Ast.Expr_unwrap_optional e -> walk_expr e
    | Ast.Expr_tuple_index (base, _) -> walk_expr base
    | Ast.Expr_intrinsic (_, args) -> List.iter walk_expr args
    | Ast.Expr_type ty -> walk_ty ty
    | Ast.Expr_asm (_, operands) ->
        List.iter (fun (e, _) -> walk_expr e) operands
    | Ast.Expr_literal _ | Ast.Expr_name _ | Ast.Expr_dot_shorthand _
    | Ast.Expr_null | Ast.Expr_unreachable | Ast.Expr_invalid ->
        ()
  and walk_ty (ty : Ast.ty) =
    match ty.tdesc with
    | Ast.Ty_name ids -> List.iter add_ref ids
    | Ast.Ty_optional t
    | Ast.Ty_pointer t
    | Ast.Ty_many_pointer t
    | Ast.Ty_slice t ->
        walk_ty t
    | Ast.Ty_sentinel_pointer (_, t) -> walk_ty t
    | Ast.Ty_array (len, t) ->
        walk_expr len;
        walk_ty t
    | Ast.Ty_tuple ts | Ast.Ty_union ts -> List.iter walk_ty ts
    | Ast.Ty_record fields ->
        List.iter (fun (f : Ast.field) -> walk_ty f.fty) fields
    | Ast.Ty_fn sig_ -> walk_sig sig_
    | Ast.Ty_applied (ids, args) ->
        List.iter add_ref ids;
        List.iter walk_ty args
    | Ast.Ty_error | Ast.Ty_literal _ | Ast.Ty_null | Ast.Ty_invalid -> ()
  and walk_sig (sig_ : Ast.fn_sig) =
    List.iter (fun (p : Ast.param) -> Option.iter walk_ty p.pty) sig_.params;
    Option.iter walk_ty sig_.ret
  and walk_block (blk : Ast.block) = List.iter walk_stmt blk.bstmts
  and walk_stmt (s : Ast.stmt) =
    match s.sdesc with
    | Ast.Stmt_expr e -> walk_expr e
    | Ast.Stmt_decl item -> walk_item item
    | Ast.Stmt_assign (target, _, e) ->
        (match target with
        | Ast.Target_expr te -> walk_expr te
        | Ast.Target_pattern _ -> ());
        walk_expr e
    | Ast.Stmt_return e -> Option.iter walk_expr e
    | Ast.Stmt_break (_, e) -> Option.iter walk_expr e
    | Ast.Stmt_continue _ | Ast.Stmt_invalid -> ()
    | Ast.Stmt_defer e | Ast.Stmt_errdefer e -> walk_expr e
    | Ast.Stmt_for (_, _, iter, body) ->
        walk_expr iter;
        walk_block body
  and walk_item (item : Ast.item) =
    match item.idesc with
    | Ast.Item_fn f ->
        walk_sig f.fsig;
        Option.iter walk_block f.fbody
    | Ast.Item_struct s ->
        List.iter (fun (f : Ast.field) -> walk_ty f.fty) s.sfields
    | Ast.Item_enum e ->
        Option.iter walk_ty e.ebacking;
        List.iter
          (fun (v : Ast.variant) ->
            List.iter (fun (f : Ast.field) -> walk_ty f.fty) v.vpayload;
            Option.iter walk_expr v.vdiscriminant)
          e.evariants
    | Ast.Item_type_alias a -> walk_ty a.tty
    | Ast.Item_binding b ->
        Option.iter walk_ty b.bty;
        Option.iter walk_expr b.binit
    | Ast.Item_test t -> walk_block t.test_body
    | Ast.Item_comptime e -> walk_expr e
    | Ast.Item_invalid -> ()
  in
  List.iter walk_item file.fitems;
  let is_used name decl_span =
    List.exists (fun (n, span) -> n = name && span <> decl_span) !refs
  in
  let allow_unused (item : Ast.item) =
    List.exists
      (fun (attr : Ast.attribute) ->
        attr.aname.name = "allow"
        && List.exists
             (fun (a : Ast.expr) ->
               match a.edesc with
               | Ast.Expr_name [ id ] -> id.name = "unused"
               | _ -> false)
             attr.aargs)
      item.iattrs
  in
  let warn span message = Diagnostic.warning ~code:"W0001" ~span message in
  List.concat_map
    (fun (item : Ast.item) ->
      if allow_unused item then []
      else
        match item.idesc with
        | Ast.Item_fn f ->
            let fn_warn =
              if
                f.fvis = Ast.Private && f.fname.name <> "main"
                && (not (String.starts_with ~prefix:"__va_" f.fname.name))
                && f.fextern = None
                && not (is_used f.fname.name f.fname.nspan)
              then
                [
                  warn f.fname.nspan ("unused function `" ^ f.fname.name ^ "`");
                ]
              else []
            in
            let param_warns =
              match f.fbody with
              | None -> []
              | Some _ ->
                  List.filter_map
                    (fun (p : Ast.param) ->
                      match p.pdesc with
                      | Ast.Param_name id
                        when (not (String.starts_with ~prefix:"_" id.name))
                             && not (is_used id.name id.nspan) ->
                          Some
                            (warn id.nspan
                               ("unused parameter `" ^ id.name ^ "`"))
                      | _ -> None)
                    f.fsig.params
            in
            fn_warn @ param_warns
        | Ast.Item_binding b -> (
            match b.bpattern.pat_desc with
            | Ast.Pat_name id
              when b.bvis = Ast.Private
                   && (not (String.starts_with ~prefix:"_" id.name))
                   && not (is_used id.name id.nspan) ->
                let is_import =
                  match b.binit with
                  | Some { Ast.edesc = Ast.Expr_intrinsic (name, _); _ } ->
                      name.name = "import"
                  | _ -> false
                in
                [
                  warn id.nspan
                    ((if is_import then "unused import `"
                      else "unused constant `")
                    ^ id.name ^ "`");
                ]
            | _ -> [])
        | _ -> [])
    file.fitems

(* User module resolution (D-MOD): @import("path") relative to the importing
   file, directory modules via index.va, cycles rejected. Stdlib short names
   stay with the checker surface table (packages paused). *)
let decode_import_literal text =
  let n = String.length text in
  if n >= 2 && text.[0] = '"' && text.[n - 1] = '"' then
    Some (String.sub text 1 (n - 2))
  else None

let imports_of_source target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  List.filter_map
    (fun (item : Va_syntax.Ast.item) ->
      match item.idesc with
      | Va_syntax.Ast.Item_binding
          {
            binit =
              Some
                {
                  Va_syntax.Ast.edesc =
                    Va_syntax.Ast.Expr_intrinsic
                      ( { Va_syntax.Ast.name = "import"; _ },
                        [
                          {
                            Va_syntax.Ast.edesc = Va_syntax.Ast.Expr_literal lit;
                            _;
                          };
                        ] );
                  _;
                };
            _;
          } ->
          decode_import_literal lit.ltext
      | _ -> None)
    file.fitems

let resolve_import_path ~from_file literal =
  let dir = Filename.dirname from_file in
  let candidates =
    [
      Filename.concat dir literal;
      Filename.concat dir (literal ^ ".va");
      Filename.concat (Filename.concat dir literal) "index.va";
    ]
  in
  List.find_opt
    (fun p -> Sys.file_exists p && not (Sys.is_directory p))
    candidates

let stdlib_names =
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

(* va.toml manifest (D-MOD-5): [dependencies] name = { path = "..." } or
   name = "..." path strings; [native] libs = ["m", ...]. Minimal TOML
   subset parser, deterministic, offline. *)
let find_manifest from_file =
  let rec go dir depth =
    if depth > 8 then None
    else
      let candidate = Filename.concat dir "va.toml" in
      if Sys.file_exists candidate then Some candidate
      else
        let parent = Filename.dirname dir in
        if parent = dir then None else go parent (depth + 1)
  in
  go (Filename.dirname from_file) 0

let manifest_deps manifest_path =
  match
    try Ok (In_channel.with_open_bin manifest_path In_channel.input_all)
    with Sys_error msg -> Error msg
  with
  | Error _ -> []
  | Ok text ->
      let section = ref "" in
      List.filter_map
        (fun line ->
          let line = String.trim line in
          if String.starts_with ~prefix:"[" line then (
            section := line;
            None)
          else if !section = "[dependencies]" then
            match String.split_on_char '=' line with
            | name :: rest -> (
                let name = String.trim name in
                let value = String.concat "=" rest in
                let extract key =
                  let parts = String.split_on_char '"' value in
                  let rec go = function
                    | a :: b :: _ ->
                        let a = String.trim a in
                        if
                          String.ends_with ~suffix:(key ^ " =") a
                          || String.ends_with ~suffix:(key ^ "=") a
                        then Some b
                        else go (b :: [])
                    | _ -> None
                  in
                  match go parts with
                  | Some _ as v -> v
                  | None -> (
                      match parts with
                      | _ :: v :: _ when not (String.contains value '{') ->
                          Some v
                      | _ -> None)
                in
                match extract "path" with
                | Some path -> Some (name, path)
                | None -> None)
            | [] -> None
          else None)
        (String.split_on_char '\n' text)

let resolve_manifest_import ~from_file literal =
  match find_manifest from_file with
  | None -> None
  | Some manifest -> (
      let root = Filename.dirname manifest in
      let head =
        match String.split_on_char '/' literal with
        | h :: _ -> h
        | [] -> literal
      in
      match List.assoc_opt head (manifest_deps manifest) with
      | Some dep_path ->
          let rest =
            if literal = head then ""
            else
              String.sub literal
                (String.length head + 1)
                (String.length literal - String.length head - 1)
          in
          let base = Filename.concat root dep_path in
          let candidates =
            [
              Filename.concat base rest;
              Filename.concat base (rest ^ ".va");
              Filename.concat (Filename.concat base rest) "index.va";
              Filename.concat base "src/lib.va";
              Filename.concat base "src/main.va";
              Filename.concat base "index.va";
            ]
          in
          List.find_opt
            (fun p -> Sys.file_exists p && not (Sys.is_directory p))
            candidates
      | None -> None)

(* Manifest validation + native libs for the package containing [file]. *)
let manifest_check file =
  match find_manifest file with
  | None -> Ok []
  | Some manifest_path -> (
      match Driver_package.parse_manifest manifest_path with
      | Error msg -> Error msg
      | Ok (manifest, parse_errors) -> (
          match
            Driver_package.validate
              (Filename.dirname manifest_path)
              manifest parse_errors
          with
          | [] -> (
              match Driver_package.verify_lockfile manifest_path with
              | Ok () -> Ok manifest.Driver_package.mnative_libs
              | Error msg -> Error msg)
          | errors -> Error (String.concat "\n" errors)))

let rename_mir_module prefix (m : Va_mir.Mir.module_) : Va_mir.Mir.module_ =
  let module Mir = Va_mir.Mir in
  let qualify name =
    if String.starts_with ~prefix:"init." name then
      let rest = String.sub name 5 (String.length name - 5) in
      if String.contains rest '.' || String.contains rest '/' then name
      else "init." ^ prefix ^ "." ^ rest
    else if String.contains name '.' || String.contains name '/' then name
    else prefix ^ "." ^ name
  in
  let rewrite_instr (instr : Mir.instr) : Mir.instr =
    let idesc =
      match instr.Mir.idesc with
      | Mir.Fn_ref [ name ] -> Mir.Fn_ref [ prefix; name ]
      | Mir.Global_ref [ name ] -> Mir.Global_ref [ prefix; name ]
      | other -> other
    in
    { instr with Mir.idesc }
  in
  {
    Mir.mfns =
      List.map
        (fun (fn : Mir.fn) ->
          if fn.Mir.fextern <> None || fn.Mir.fname = "decl" then fn
          else
            {
              fn with
              Mir.fname = qualify fn.Mir.fname;
              fblocks =
                List.map
                  (fun (b : Mir.block) ->
                    {
                      b with
                      Mir.binstrs = List.map rewrite_instr b.Mir.binstrs;
                    })
                  fn.Mir.fblocks;
            })
        m.Mir.mfns;
    mglobals =
      List.map
        (fun (g : Mir.global) ->
          { g with Mir.gname = prefix ^ "." ^ g.Mir.gname })
        m.Mir.mglobals;
    mdecls = m.Mir.mdecls;
    mlink_libs = m.Mir.mlink_libs;
  }

let dedup_by key xs =
  let seen = ref [] in
  List.filter
    (fun x ->
      let k = key x in
      if List.mem k !seen then false
      else (
        seen := k :: !seen;
        true))
    xs

let merge_mir modules : Va_mir.Mir.module_ =
  let module Mir = Va_mir.Mir in
  {
    Mir.mfns =
      dedup_by
        (fun fn -> fn.Mir.fname)
        (List.concat_map (fun m -> m.Mir.mfns) modules);
    mglobals =
      dedup_by
        (fun g -> g.Mir.gname)
        (List.concat_map (fun m -> m.Mir.mglobals) modules);
    mdecls =
      dedup_by
        (function
          | Mir.Decl_struct (n, _, _) -> n
          | Mir.Decl_enum (n, _, _, _) -> n
          | Mir.Decl_alias (n, _) -> n)
        (List.concat_map (fun m -> m.Mir.mdecls) modules);
    mlink_libs =
      List.concat_map (fun m -> m.Mir.mlink_libs) modules
      |> List.sort_uniq compare;
  }

let rec load_hir ?config ~(target : Target.t) ~visited ~file source =
  if List.mem file visited then
    Error
      (Printf.sprintf "error[E0203]: import cycle involving %s (D-MOD)" file)
  else
    let literals = imports_of_source target source in
    let rec load_imports acc = function
      | [] -> Ok (List.rev acc)
      | literal :: rest -> (
          match
            match resolve_import_path ~from_file:file literal with
            | Some _ as p -> p
            | None -> resolve_manifest_import ~from_file:file literal
          with
          | None ->
              if List.mem literal stdlib_names then load_imports acc rest
              else
                Error
                  (Printf.sprintf
                     "error[E0202]: unknown import \"%s\" from %s: no such \
                      file, manifest dependency, or stdlib package (D-MOD-2)"
                     literal file)
          | Some path -> (
              match read_source path with
              | Error msg -> Error msg
              | Ok dep_source -> (
                  match
                    load_hir ?config ~target ~visited:(file :: visited)
                      ~file:path dep_source
                  with
                  | Error _ as e -> e
                  | Ok (dep_hir, dep_mirs, dep_imports) ->
                      load_imports
                        ((literal, path, dep_hir, dep_mirs, dep_imports) :: acc)
                        rest)))
    in
    match load_imports [] literals with
    | Error _ as e -> e
    | Ok deps -> (
        let imports =
          List.concat_map
            (fun (lit, path, hir, _, transitive) ->
              (lit, path, hir) :: transitive)
            deps
        in
        match
          Va_hir.lower_module_with_imports ~target
            ~imports:(List.map (fun (lit, _, hir) -> (lit, hir)) imports)
            source
        with
        | Error diags -> Error (format_diagnostics ?config ~file ~source diags)
        | Ok hir -> (
            match Va_mir.lower_module_with_warnings ~target hir with
            | Error diags ->
                Error (format_diagnostics ?config ~file ~source diags)
            | Ok (mir, warnings) -> (
                let is_root =
                  match config with
                  | Some c -> c.Cli.source = Some file
                  | None -> visited = []
                in
                let all_warnings =
                  warnings
                  @ if is_root then unused_warnings target source else []
                in
                let kept, promoted = apply_warning_policy config all_warnings in
                if kept <> [] then
                  prerr_endline (format_diagnostics ?config ~file ~source kept);
                if promoted then
                  Error
                    (format_diagnostics ?config ~file ~source kept
                    ^ "\nerror: warnings promoted to errors by -Werror")
                else
                  let canonical path =
                    try Unix.realpath path with Unix.Unix_error _ -> path
                  in
                  let dep_mirs =
                    List.concat_map
                      (fun (_, path, _, mirs, _) ->
                        List.map (rename_mir_module (canonical path)) mirs)
                      deps
                  in
                  (* Imported type declarations join the root module so MIR
                   and codegen see struct/enum layouts. *)
                  let dep_decls =
                    dedup_by
                      (fun (item : Va_hir.Hir.item) ->
                        match item.Va_hir.Hir.idesc with
                        | Va_hir.Hir.Item_struct { sname; _ } -> sname
                        | Va_hir.Hir.Item_enum { ename; _ } -> ename
                        | Va_hir.Hir.Item_type_alias { tname; _ } -> tname
                        | _ -> "")
                      (List.concat_map
                         (fun (_, _, dep_hir, _, _) ->
                           List.filter
                             (fun (item : Va_hir.Hir.item) ->
                               match item.Va_hir.Hir.idesc with
                               | Va_hir.Hir.Item_struct _
                               | Va_hir.Hir.Item_enum _
                               | Va_hir.Hir.Item_type_alias _ ->
                                   true
                               | _ -> false)
                             dep_hir.Va_hir.Hir.mitems)
                         deps)
                  in
                  let hir =
                    {
                      hir with
                      Va_hir.Hir.mitems = dep_decls @ hir.Va_hir.Hir.mitems;
                    }
                  in
                  (* Re-lower root MIR with layouts present. *)
                  match Va_mir.lower_module_with_warnings ~target hir with
                  | Error diags ->
                      Error (format_diagnostics ?config ~file ~source diags)
                  | Ok (mir, _) ->
                      let rewrite_refs (m : Va_mir.Mir.module_) =
                        let module Mir = Va_mir.Mir in
                        let map_path = function
                          | lit :: rest -> (
                              match
                                List.find_opt (fun (l, _, _) -> l = lit) imports
                              with
                              | Some (_, path, _) -> canonical path :: rest
                              | None -> lit :: rest)
                          | [] -> []
                        in
                        {
                          m with
                          Mir.mfns =
                            List.map
                              (fun (fn : Mir.fn) ->
                                {
                                  fn with
                                  Mir.fblocks =
                                    List.map
                                      (fun (b : Mir.block) ->
                                        {
                                          b with
                                          Mir.binstrs =
                                            List.map
                                              (fun (instr : Mir.instr) ->
                                                let idesc =
                                                  match instr.Mir.idesc with
                                                  | Mir.Fn_ref path ->
                                                      Mir.Fn_ref (map_path path)
                                                  | Mir.Global_ref path ->
                                                      Mir.Global_ref
                                                        (map_path path)
                                                  | other -> other
                                                in
                                                { instr with Mir.idesc })
                                              b.Mir.binstrs;
                                        })
                                      fn.Mir.fblocks;
                                })
                              m.Mir.mfns;
                        }
                      in
                      Ok (hir, dep_mirs @ [ rewrite_refs mir ], imports))))

and read_source path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error msg

let compile_source ?config ?(file = "<input>") ~(target : Target.t) source =
  match load_hir ?config ~target ~visited:[] ~file source with
  | Error _ as e -> e
  | Ok (hir, mirs, _imports) -> (
      let has_main =
        List.exists
          (fun (item : Va_hir.Hir.item) ->
            match item.Va_hir.Hir.idesc with
            | Va_hir.Hir.Item_fn { fname = "main"; _ } -> true
            | _ -> false)
          hir.Va_hir.Hir.mitems
      in
      if not has_main then Error "error[E0300]: no `main` function (D-RUN-1)"
      else
        let merged = merge_mir mirs in
        let debug_info =
          match config with
          | Some c -> c.Cli.debug_info || c.Cli.mode = Target.Debug
          | None -> false
        in
        let ir =
          Va_codegen.emit_module ~source:(file, source) ~debug_info ~target
            merged
        in
        match Va_codegen.check_llvm_ir ir with
        | Error msg -> Error msg
        | Ok () -> Ok (ir, merged.Va_mir.Mir.mlink_libs))

let default_output () = if Sys.win32 then "a.exe" else "a.out"

let fail msg =
  if
    String.starts_with ~prefix:"error" msg || String.starts_with ~prefix:"{" msg
  then prerr_endline msg
  else prerr_endline ("error: " ^ msg);
  exit 1

let dump_ir config =
  let target = target_of_config config in
  let file = Option.value config.Cli.source ~default:"<input>" in
  let source =
    match config.Cli.source with
    | None -> "fn main(): i32 { 42 }"
    | Some path -> (
        match read_source path with
        | Ok source -> source
        | Error msg -> fail msg)
  in
  match load_hir ~config ~target ~visited:[] ~file source with
  | Error msg -> fail msg
  | Ok (_hir, mirs, _imports) ->
      let mir = merge_mir mirs in
      if Sys.getenv_opt "VA_DUMP_LLVM" = Some "1" then
        print_string
          (Va_codegen.emit_module ~source:(file, source)
             ~debug_info:
               (config.Cli.debug_info || config.Cli.mode = Target.Debug)
             ~target mir)
      else print_endline (Va_mir.Mir_pp.module_to_string mir)

let lex_source config path =
  match read_source path with
  | Error msg -> fail msg
  | Ok source -> (
      let out =
        Va_syntax.Lexer.tokenize_recover (target_of_config config) source
      in
      List.iter
        (fun (tok : Va_syntax.Token.t) ->
          print_endline (Va_syntax.Token.show tok))
        out.tokens;
      match out.diagnostics with
      | [] -> ()
      | diags ->
          List.iter
            (fun (diag : Diagnostic.t) -> prerr_endline (Diagnostic.show diag))
            diags;
          exit 1)

let build (config : Cli.config) =
  let target = target_of_config config in
  let source =
    match config.Cli.source with
    | None -> Ok "fn main(): i32 { 42 }"
    | Some path -> read_source path
  in
  let file = match config.Cli.source with Some p -> p | None -> "<input>" in
  (match config.Cli.sanitize with
  | None | Some "undefined" ->
      (* Undefined-behavior checks are always on in safe VA (checked
         arithmetic, bounds, null): --sanitize undefined is satisfied
         by construction. *)
      ()
  | Some ("address" | "thread") ->
      prerr_endline
        "error: --sanitize address/thread is not implemented yet: VA \
         has          no allocator instrumentation or race detector in the \
         runtime;          refusing to silently ignore the flag (D-CMP-3)";
      exit 2
  | Some other ->
      prerr_endline ("error: unknown sanitizer " ^ other);
      exit 2);
  match
    Result.bind source (fun source ->
        match manifest_check file with
        | Error msg -> Error msg
        | Ok native_libs ->
            Result.map
              (fun (ir, libs) -> (ir, libs @ native_libs))
              (compile_source ~config ~file ~target source))
  with
  | Error _ as err -> err
  | Ok (llvm_ir, link_libs) ->
      let output =
        match config.Cli.output with Some o -> o | None -> default_output ()
      in
      Llvm_toolchain.build
        ~libs:(config.Cli.libs @ link_libs)
        ~target ~llvm_ir ~output

let run_program path =
  let absolute = Filename.concat (Sys.getcwd ()) path in
  try
    let pid =
      Unix.create_process absolute [| absolute |] Unix.stdin Unix.stdout
        Unix.stderr
    in
    match snd (Unix.waitpid [] pid) with
    | Unix.WEXITED code -> code
    | Unix.WSIGNALED signal -> 128 + signal
    | Unix.WSTOPPED signal -> 128 + signal
  with Unix.Unix_error (err, _, _) ->
    prerr_endline
      ("error: failed to run " ^ path ^ ": " ^ Unix.error_message err);
    1

let check config =
  let target = target_of_config config in
  match config.Cli.source with
  | None ->
      prerr_endline "error: va check requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source -> (
          match manifest_check path with
          | Error msg -> fail msg
          | Ok _ -> (
              match load_hir ~config ~target ~visited:[] ~file:path source with
              | Error msg -> fail msg
              | Ok _ -> ())))

let explain config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va explain requires a diagnostic CODE";
      exit 2
  | Some code -> (
      match Diagnostic.explain code with
      | Some text -> print_endline text
      | None ->
          prerr_endline ("error: unknown diagnostic code " ^ code);
          exit 1)

(* Test/bench runner (D-TOO-3): each test/bench item is renamed to a
   function and run in its own process via a synthesized main, so a panic
   in one test does not hide the rest. *)
let trim_left s =
  let rec go i =
    if i < String.length s && (s.[i] = ' ' || s.[i] = '\t') then go (i + 1)
    else String.sub s i (String.length s - i)
  in
  go 0

let case_of_line line =
  let t = trim_left line in
  let parse kind =
    let prefix = kind ^ " \"" in
    if String.starts_with ~prefix t then
      match String.index_from_opt t (String.length prefix) '"' with
      | Some stop ->
          Some
            ( kind,
              String.sub t (String.length prefix) (stop - String.length prefix)
            )
      | None -> None
    else None
  in
  match parse "test" with Some _ as r -> r | None -> parse "bench"

let test_items source =
  String.split_on_char '\n' source |> List.filter_map case_of_line

let rename_tests source =
  let counter = ref 0 in
  String.split_on_char '\n' source
  |> List.map (fun line ->
      match case_of_line line with
      | Some _ ->
          incr counter;
          Printf.sprintf "fn __va_case_%d(): void {" !counter
      | None ->
          let t = trim_left line in
          if
            String.starts_with ~prefix:"fn main(" t
            || String.starts_with ~prefix:"fn main (" t
          then "fn __va_user_main" ^ String.sub t 7 (String.length t - 7)
          else line)
  |> String.concat "\n"

let run_cases config ~bench =
  let target = target_of_config config in
  match config.Cli.source with
  | None ->
      prerr_endline "error: va test/bench requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source ->
          let items =
            List.filter
              (fun (kind, name) ->
                (kind = if bench then "bench" else "test")
                &&
                match config.Cli.filter with
                | None -> true
                | Some f ->
                    let rec contains i =
                      i + String.length f <= String.length name
                      && (String.sub name i (String.length f) = f
                         || contains (i + 1))
                    in
                    contains 0)
              (test_items source)
          in
          if items = [] then (
            Printf.printf "0 %s\n" (if bench then "benches" else "tests");
            exit 0);
          let renamed = rename_tests source in
          let all_items = test_items source in
          let failures = ref 0 in
          List.iter
            (fun (_, name) ->
              let idx =
                let rec find i = function
                  | [] -> 0
                  | (_, n) :: rest ->
                      if n = name then i + 1 else find (i + 1) rest
                in
                find 0 all_items
              in
              let main_src =
                if bench then
                  Printf.sprintf
                    "\n\
                     fn main(): i32 {\n\
                    \    var i: i32 = 0\n\
                    \    while i < 1000 {\n\
                    \        __va_case_%d()\n\
                    \        i = i + 1\n\
                    \    }\n\
                    \    0\n\
                     }\n"
                    idx
                else
                  Printf.sprintf "\nfn main(): i32 { __va_case_%d()\n    0\n}\n"
                    idx
              in
              match
                compile_source ~config ~file:path ~target (renamed ^ main_src)
              with
              | Error msg ->
                  incr failures;
                  Printf.printf "FAIL %s (compile)\n%s\n" name msg
              | Ok (ir, link_libs) -> (
                  let output = default_output () in
                  match
                    Llvm_toolchain.build ~libs:link_libs ~target ~llvm_ir:ir
                      ~output
                  with
                  | Error msg ->
                      incr failures;
                      Printf.printf "FAIL %s (link) %s\n" name msg
                  | Ok () ->
                      let started = Unix.gettimeofday () in
                      let code = run_program output in
                      let elapsed = Unix.gettimeofday () -. started in
                      if code = 0 then
                        if bench then
                          Printf.printf "bench %s: %.3f ms/iter (1000 iters)\n"
                            name
                            (elapsed *. 1000.0 /. 1000.0)
                        else Printf.printf "ok %s\n" name
                      else (
                        incr failures;
                        Printf.printf "FAIL %s (exit %d)\n" name code)))
            items;
          Printf.printf "%d passed, %d failed\n"
            (List.length items - !failures)
            !failures;
          if !failures > 0 then exit 1)

(* Formatter v1: normalize indentation by brace depth, trim trailing
   whitespace, single final newline. Lines inside fenced strings are
   left untouched. *)
(* Formatter (D-TOO-1): parse-validated, trivia-aware line formatter.
   Brace depth and spacing normalization consider only code segments:
   braces/spaces inside strings, char literals, and comments are never
   touched, and fenced-string content lines are preserved verbatim. *)
let format_source source =
  let trim s =
    let n = String.length s in
    let i = ref 0 in
    while !i < n && (s.[!i] = ' ' || s.[!i] = '\t' || s.[!i] = '\r') do
      incr i
    done;
    let j = ref n in
    while
      !j > !i && (s.[!j - 1] = ' ' || s.[!j - 1] = '\t' || s.[!j - 1] = '\r')
    do
      decr j
    done;
    String.sub s !i (!j - !i)
  in
  (* Split a line into (is_code, segment) pieces. *)
  let segments line =
    let n = String.length line in
    let rec go i acc =
      if i >= n then List.rev acc
      else if line.[i] = '"' then (
        let j = ref (i + 1) in
        while !j < n && line.[!j] <> '"' do
          if line.[!j] = '\\' then incr j;
          incr j
        done;
        let j = min n (!j + 1) in
        go j ((false, String.sub line i (j - i)) :: acc))
      else if line.[i] = '\'' then (
        let j = ref (i + 1) in
        while !j < n && line.[!j] <> '\'' do
          if line.[!j] = '\\' then incr j;
          incr j
        done;
        let j = min n (!j + 1) in
        go j ((false, String.sub line i (j - i)) :: acc))
      else if i + 1 < n && line.[i] = '/' && line.[i + 1] = '/' then
        List.rev ((false, String.sub line i (n - i)) :: acc)
      else if i + 1 < n && line.[i] = '/' && line.[i + 1] = '*' then (
        let j = ref (i + 2) in
        while !j + 1 < n && not (line.[!j] = '*' && line.[!j + 1] = '/') do
          incr j
        done;
        let j = min n (!j + 2) in
        go j ((false, String.sub line i (j - i)) :: acc))
      else
        let j = ref i in
        while
          !j < n
          && line.[!j] <> '"'
          && line.[!j] <> '\''
          && not
               (!j + 1 < n
               && line.[!j] = '/'
               && (line.[!j + 1] = '/' || line.[!j + 1] = '*'))
        do
          incr j
        done;
        go !j ((true, String.sub line i (!j - i)) :: acc)
    in
    go 0 []
  in
  let normalize_code s =
    let buf = Buffer.create (String.length s + 8) in
    let n = String.length s in
    let prev = ref ' ' in
    let i = ref 0 in
    let emit_space () =
      if Buffer.length buf > 0 then
        let last = Buffer.nth buf (Buffer.length buf - 1) in
        if last <> ' ' && last <> '(' && last <> '[' && last <> '#' then
          Buffer.add_char buf ' '
    in
    while !i < n do
      let c = s.[!i] in
      if c = ' ' || c = '\t' then (
        (* Collapse runs; spacing rules below re-add where needed. *)
        let j = ref !i in
        while !j < n && (s.[!j] = ' ' || s.[!j] = '\t') do
          incr j
        done;
        if !j < n && Buffer.length buf > 0 then (
          let next = s.[!j] in
          let last = Buffer.nth buf (Buffer.length buf - 1) in
          if
            last <> ' '
            && not
                 (List.mem next [ ','; ')'; ']'; '.'; '?'; ':' ]
                 || List.mem last [ '('; '['; '.'; '#'; '@' ])
          then Buffer.add_char buf ' ';
          i := !j))
      else if
        List.mem c [ '+'; '-'; '*'; '/'; '%'; '='; '<'; '>'; '&'; '|'; '^' ]
      then (
        (* Operator: space around, except unary/pointer/compound forms
           handled by looking at neighbours. *)
        let two = if !i + 1 < n then String.sub s !i 2 else String.make 1 c in
        let op, len =
          if
            List.mem two
              [
                "==";
                "!=";
                "<=";
                ">=";
                "&&";
                "||";
                "+=";
                "-=";
                "*=";
                "/=";
                "%=";
                "&=";
                "|=";
                "^=";
                "<<";
                ">>";
                "=>";
                "+%";
                "-%";
                "*%";
                "+|";
                "-|";
                "*|";
              ]
          then (two, 2)
          else (String.make 1 c, 1)
        in
        let last =
          if Buffer.length buf > 0 then Buffer.nth buf (Buffer.length buf - 1)
          else ' '
        in
        let unary_context =
          List.mem last [ '('; '['; ','; '='; ':'; ' '; '{'; '!' ]
        in
        if
          (c = '*' || c = '&' || c = '-' || c = '+')
          && unary_context
          && op = String.make 1 c
        then (
          if last = ':' || last = ',' then emit_space ();
          Buffer.add_string buf op)
        else (
          emit_space ();
          Buffer.add_string buf op;
          Buffer.add_char buf ' ');
        prev := c;
        i := !i + len)
      else if c = ',' then (
        Buffer.add_char buf ',';
        Buffer.add_char buf ' ';
        prev := c;
        incr i)
      else if c = ':' then (
        if !i + 1 < n && s.[!i + 1] = ':' then (
          Buffer.add_string buf "::";
          i := !i + 2)
        else (
          Buffer.add_string buf ": ";
          incr i);
        prev := c)
      else if c = '.' then (
        if !i + 2 < n && String.sub s !i 3 = "..." then (
          Buffer.add_string buf "...";
          i := !i + 3)
        else if !i + 1 < n && s.[!i + 1] = '.' then
          if !i + 2 < n && s.[!i + 2] = '=' then (
            Buffer.add_string buf "..=";
            i := !i + 3)
          else (
            Buffer.add_string buf "..";
            i := !i + 2)
        else (
          Buffer.add_char buf '.';
          incr i);
        prev := c)
      else if c = '{' then (
        emit_space ();
        Buffer.add_char buf '{';
        if !i + 1 < n && s.[!i + 1] <> '}' then Buffer.add_char buf ' ';
        prev := c;
        incr i)
      else if c = '}' then (
        (if Buffer.length buf > 0 then
           let last = Buffer.nth buf (Buffer.length buf - 1) in
           if last <> ' ' && last <> '{' then Buffer.add_char buf ' ');
        Buffer.add_char buf '}';
        prev := c;
        incr i)
      else if c = '(' || c = '[' then (
        Buffer.add_char buf c;
        prev := c;
        incr i)
      else if c = ')' || c = ']' then (
        Buffer.add_char buf c;
        prev := c;
        incr i)
      else (
        Buffer.add_char buf c;
        prev := c;
        incr i)
    done;
    trim (Buffer.contents buf)
  in
  let normalize_line line =
    segments line
    |> List.map (fun (is_code, seg) ->
        if is_code then normalize_code seg else seg)
    |> String.concat " " |> trim
    (* A space before a trailing comment is kept; remove space that
       normalization inserted before punctuation segments. *)
  in
  let brace_delta line =
    segments line
    |> List.fold_left
         (fun acc (is_code, seg) ->
           if not is_code then acc
           else
             String.fold_left
               (fun a c ->
                 if c = '{' then a + 1 else if c = '}' then a - 1 else a)
               acc seg)
         0
  in
  let lines = String.split_on_char '\n' source in
  let depth = ref 0 in
  let in_fence = ref false in
  let blank_run = ref 0 in
  let out =
    List.filter_map
      (fun line ->
        let trimmed = trim line in
        if !in_fence then
          if String.length trimmed >= 3 && String.sub trimmed 0 3 = "```" then (
            in_fence := false;
            let indent = String.make (max 0 !depth * 4) ' ' in
            Some (indent ^ trimmed))
          else Some line
        else if trimmed = "" then (
          incr blank_run;
          if !blank_run > 1 then None else Some "")
        else (
          blank_run := 0;
          if String.length trimmed >= 3 && String.sub trimmed 0 3 = "```" then
            in_fence := true;
          let dedent =
            if String.length trimmed > 0 && trimmed.[0] = '}' then 1 else 0
          in
          let indent = String.make (max 0 (!depth - dedent) * 4) ' ' in
          depth := max 0 (!depth + brace_delta trimmed);
          Some (indent ^ normalize_line trimmed)))
      lines
  in
  let text = String.concat "\n" out in
  let text =
    let n = ref (String.length text) in
    while !n > 0 && text.[!n - 1] = '\n' do
      decr n
    done;
    String.sub text 0 !n
  in
  text ^ "\n"

let fmt config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va fmt requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source -> (
          let target = target_of_config config in
          match Va_syntax.Parser.parse_file_recover target source with
          | _, (_ :: _ as diags) ->
              fail (format_diagnostics ~config ~file:path ~source diags)
          | _, [] ->
              let formatted = format_source source in
              if config.Cli.check_only then (
                if formatted <> source then (
                  prerr_endline (path ^ " is not formatted");
                  exit 1))
              else
                Out_channel.with_open_bin path (fun oc ->
                    Out_channel.output_string oc formatted)))

(* Tooling (D-TOO-1/6/8/9): doc generation, lint, package scaffold,
   minimal LSP over stdio, and fix (formatter + machine-applicable
   lint fixes). *)
let doc config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va doc requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source -> (
          let target = target_of_config config in
          let file, _ = Va_syntax.Parser.parse_file_recover target source in
          let esc s =
            String.concat ""
              (List.map
                 (function
                   | '<' -> "&lt;"
                   | '>' -> "&gt;"
                   | '&' -> "&amp;"
                   | '"' -> "\\\""
                   | c -> String.make 1 c)
                 (List.init (String.length s) (String.get s)))
          in
          let items =
            List.filter_map
              (fun (item : Va_syntax.Ast.item) ->
                let name, kind =
                  match item.idesc with
                  | Va_syntax.Ast.Item_fn f -> (f.fname.name, "fn")
                  | Va_syntax.Ast.Item_struct st -> (st.sname.name, "struct")
                  | Va_syntax.Ast.Item_enum e -> (e.ename.name, "enum")
                  | Va_syntax.Ast.Item_type_alias a -> (a.tname.name, "type")
                  | Va_syntax.Ast.Item_binding b -> (
                      match b.bpattern.pat_desc with
                      | Va_syntax.Ast.Pat_name id -> (id.name, "binding")
                      | _ -> ("", "binding"))
                  | Va_syntax.Ast.Item_test _ | Va_syntax.Ast.Item_comptime _
                  | Va_syntax.Ast.Item_invalid ->
                      ("", "")
                in
                if name = "" then None
                else
                  let docs =
                    String.concat "\n"
                      (List.map
                         (fun (d : Va_syntax.Ast.doc) -> d.dtext)
                         item.idocs)
                  in
                  Some (name, kind, docs))
              file.fitems
          in
          match config.Cli.message_format with
          | `Json ->
              print_endline
                ("["
                ^ String.concat ","
                    (List.map
                       (fun (name, kind, docs) ->
                         Printf.sprintf
                           "{\"name\":\"%s\",\"kind\":\"%s\",\"doc\":\"%s\"}"
                           (esc name) kind (esc docs))
                       items)
                ^ "]")
          | `Human ->
              print_endline "<!DOCTYPE html><html><body>";
              List.iter
                (fun (name, kind, docs) ->
                  Printf.printf "<h2>%s %s</h2><p>%s</p>\n" kind (esc name)
                    (esc docs))
                items;
              print_endline "</body></html>"))

let lint_source path source =
  (* L0001 unused binding: name bound but never referenced again. *)
  let lines = String.split_on_char '\n' source in
  let warnings = ref [] in
  List.iteri
    (fun i line ->
      let trimmed = String.trim line in
      let binding_name =
        let prefixes = [ "var "; "const "; "comptime const " ] in
        List.find_map
          (fun prefix ->
            let idx =
              let n = String.length prefix and h = String.length trimmed in
              let rec go i =
                if i + n > h then None
                else if String.sub trimmed i n = prefix then Some i
                else go (i + 1)
              in
              go 0
            in
            match idx with
            | Some idx ->
                let rest =
                  String.sub trimmed
                    (idx + String.length prefix)
                    (String.length trimmed - idx - String.length prefix)
                in
                let name =
                  String.split_on_char ' ' rest
                  |> List.hd |> String.split_on_char ':' |> List.hd
                  |> String.split_on_char '=' |> List.hd |> String.trim
                in
                if name = "" || String.starts_with ~prefix:"_" name then None
                else Some name
            | None -> None)
          prefixes
      in
      match binding_name with
      | Some name ->
          let uses =
            List.fold_left
              (fun acc l ->
                if
                  String.split_on_char ' ' l
                  |> List.exists (fun w ->
                      String.trim w = name
                      || String.starts_with ~prefix:(name ^ ".") (String.trim w)
                      || String.starts_with ~prefix:(name ^ "(") (String.trim w)
                      || String.starts_with ~prefix:(name ^ "[") (String.trim w))
                then acc + 1
                else acc)
              0 lines
          in
          if uses <= 1 then
            warnings :=
              Printf.sprintf "%s:%d: warning[L0001]: unused variable `%s`" path
                (i + 1) name
              :: !warnings
      | None -> ())
    lines;
  List.rev !warnings

let lint config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va lint requires a SOURCE file";
      exit 2
  | Some path -> (
      match read_source path with
      | Error msg -> fail msg
      | Ok source ->
          let warnings = lint_source path source in
          List.iter print_endline warnings;
          if warnings <> [] && config.Cli.check_only then exit 1)

let new_package config =
  match config.Cli.source with
  | None ->
      prerr_endline "error: va new requires a package NAME";
      exit 2
  | Some name ->
      if not (Driver_package.valid_package_name name) then
        fail ("error: invalid package name `" ^ name ^ "`");
      if Sys.file_exists name then fail ("error: " ^ name ^ " already exists");
      Unix.mkdir name 0o755;
      Unix.mkdir (Filename.concat name "src") 0o755;
      Out_channel.with_open_bin (Filename.concat name "va.toml") (fun oc ->
          Printf.fprintf oc
            "name = \"%s\"\n\
             version = \"0.1.0\"\n\
             edition = \"2026\"\n\n\
             [dependencies]\n"
            name);
      Out_channel.with_open_bin
        (Filename.concat (Filename.concat name "src") "main.va")
        (fun oc -> Out_channel.output_string oc "fn main(): i32 { 0 }\n");
      Printf.printf "created package %s\n" name

let lsp config = Driver_lsp.run ~target:(target_of_config config) ~format_source

let run () =
  match Cli.eval () with
  | Cli.Help | Cli.Version -> exit Cmdliner.Cmd.Exit.ok
  | Cli.Invalid_cli -> exit 2 (* D-RUN-3 usage error *)
  | Cli.Config config -> (
      if config.dump_ir && config.command <> Cli.Dump_ir then
        fail "--ir is only valid with va dump";
      match config.command with
      | Cli.Build -> (
          match build config with Ok () -> () | Error msg -> fail msg)
      | Cli.Run -> (
          match build config with
          | Error msg -> fail msg
          | Ok () ->
              exit
                (run_program
                   (match config.Cli.output with
                   | Some o -> o
                   | None -> default_output ())))
      | Cli.Dump_ir -> dump_ir config
      | Cli.Lex -> (
          match config.source with
          | None ->
              prerr_endline "error: va lex requires a SOURCE file";
              exit 2
          | Some path -> lex_source config path)
      | Cli.Check -> check config
      | Cli.Explain -> explain config
      | Cli.Test -> run_cases config ~bench:false
      | Cli.Bench -> run_cases config ~bench:true
      | Cli.Fmt -> fmt config
      | Cli.Doc -> doc config
      | Cli.Lint -> lint config
      | Cli.New -> new_package config
      | Cli.Lsp -> lsp config
      | Cli.Fix ->
          fmt config;
          lint config
      | Cli.Add -> (
          match (config.Cli.source, config.Cli.extra) with
          | Some name, Some path -> (
              match Driver_package.add_dep (Sys.getcwd ()) name path with
              | Ok msg -> print_endline msg
              | Error msg -> fail msg)
          | _ ->
              prerr_endline "error: va add requires NAME and PATH";
              exit 2)
      | Cli.Remove -> (
          match config.Cli.source with
          | Some name -> (
              match Driver_package.remove_dep (Sys.getcwd ()) name with
              | Ok msg -> print_endline msg
              | Error msg -> fail msg)
          | None ->
              prerr_endline "error: va remove requires NAME";
              exit 2)
      | Cli.Update -> (
          match Driver_package.update (Sys.getcwd ()) with
          | Ok msg -> print_endline msg
          | Error msg -> fail msg))
