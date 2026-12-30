open Va_base
module Ast = Va_syntax.Ast

(* D3 (decision 0079, M2): every provably dead branch is removed, but a
   branch may skip type checking only when the target facts alone
   (os, arch, abi, endian, ptr_bits, through aliases and helpers)
   prove it cannot run. Mixed conditions treat every non-target part
   as unknown for that question, so [TRACE && builtin.os == .linux]
   is skipped on Windows and checked on Linux even when [TRACE] is
   false. Branches dead for non-target reasons (constant flags,
   [builtin.optimize]) are kept for type checking under a literal
   condition and removed when MIR lowering folds that literal.
   Conditions and switch case labels are always checked: a pruned
   [if] keeps its condition as a discarded statement, and a pruned
   [switch] arm label is validated here or the switch is left alone
   for the type checker to report. *)

type tri = TTrue | TFalse | TUnknown
type mode = Target_only | Full

type env = {
  aliases : string list;
  consts : (string * Ast.expr) list;
  helpers : (string * (string list * Ast.expr)) list;
  in_comptime : bool;
}

let empty_env = { aliases = []; consts = []; helpers = []; in_comptime = false }

let is_builtin_import = function
  | {
      Ast.edesc =
        Ast.Expr_intrinsic
          ( { Ast.name = "import"; _ },
            [ { Ast.edesc = Ast.Expr_literal { Ast.ltext = text; _ }; _ } ] );
      _;
    } ->
      text = "\"builtin\""
  | _ -> false

let builtin_aliases (file : Ast.file) =
  List.filter_map
    (fun (item : Ast.item) ->
      match item.idesc with
      | Ast.Item_binding
          {
            bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
            binit = Some init;
            _;
          }
        when is_builtin_import init ->
          Some id.name
      | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _
      | Ast.Item_type_alias _ | Ast.Item_binding _ | Ast.Item_test _
      | Ast.Item_comptime _ | Ast.Item_invalid ->
          None)
    file.fitems

let param_names (sig_ : Ast.fn_sig) =
  List.filter_map
    (fun (p : Ast.param) ->
      match p.pdesc with Ast.Param_name id -> Some id.name | _ -> None)
    sig_.params

let helper_of_item (item : Ast.item) =
  match item.idesc with
  | Ast.Item_fn f -> (
      match f.fbody with
      | Some { Ast.bstmts = [ { Ast.sdesc = Ast.Stmt_return (Some e); _ } ]; _ }
      | Some { Ast.bstmts = [ { Ast.sdesc = Ast.Stmt_expr e; _ } ]; _ } ->
          let names = param_names f.fsig in
          if List.length names = List.length f.fsig.params then
            Some (f.fname.name, (names, e))
          else None
      | _ -> None)
  | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
  | Ast.Item_binding _ | Ast.Item_test _ | Ast.Item_comptime _
  | Ast.Item_invalid ->
      None

let const_of_item (item : Ast.item) =
  match item.idesc with
  | Ast.Item_binding
      {
        bkind = Ast.Bind_const | Ast.Bind_comptime_const;
        bpattern = { Ast.pat_desc = Ast.Pat_name id; _ };
        binit = Some init;
        _;
      } ->
      Some (id.name, init)
  | Ast.Item_fn _ | Ast.Item_struct _ | Ast.Item_enum _ | Ast.Item_type_alias _
  | Ast.Item_binding _ | Ast.Item_test _ | Ast.Item_comptime _
  | Ast.Item_invalid ->
      None

let env_of_file (file : Ast.file) =
  {
    aliases = builtin_aliases file;
    consts = List.filter_map const_of_item file.fitems;
    helpers = List.filter_map helper_of_item file.fitems;
    in_comptime = false;
  }

let shadow env names =
  {
    env with
    consts = List.filter (fun (n, _) -> not (List.mem n names)) env.consts;
    helpers = List.filter (fun (n, _) -> not (List.mem n names)) env.helpers;
  }

let rec pattern_names (p : Ast.pattern) =
  match p.pat_desc with
  | Ast.Pat_name id -> [ id.name ]
  | Ast.Pat_tuple ps -> List.concat_map pattern_names ps
  | Ast.Pat_record (_, fields) ->
      List.concat_map
        (fun (id, sub) ->
          match sub with Some p -> pattern_names p | None -> [ id.Ast.name ])
        fields
  | Ast.Pat_wildcard | Ast.Pat_literal _ | Ast.Pat_range _ | Ast.Pat_path _
  | Ast.Pat_type _ | Ast.Pat_invalid ->
      []

let member_value (target : Target.t) = function
  | "os" -> Some (Target.os_to_string target.os)
  | "arch" -> Some (Target.arch_to_string target.arch)
  | "endian" ->
      Some
        (match target.endian with
        | Target.Little -> "little"
        | Target.Big -> "big")
  | "abi" -> Some (Target.abi_to_string target.abi)
  | "optimize" -> Some (Target.optimize_to_string target.optimize)
  | "ptr_bits" -> Some (string_of_int target.ptr_bits)
  | "simd_bits" -> Some (string_of_int (Target.simd_bits target))
  | "compiler_version" -> Some ("\"" ^ Target.compiler_version ^ "\"")
  | "target_name" -> Some ("\"" ^ Target.target_name target ^ "\"")
  | _ -> None

let is_target_member = function
  | "os" | "arch" | "abi" | "endian" | "ptr_bits" | "simd_bits" -> true
  | _ -> false

let valid_values = function
  | "os" ->
      Some [ "linux"; "macos"; "windows"; "freebsd"; "wasi"; "freestanding" ]
  | "arch" -> Some [ "x86_64"; "aarch64"; "riscv64"; "x86"; "arm"; "wasm32" ]
  | "abi" -> Some [ "gnu"; "musl"; "msvc"; "none" ]
  | "endian" -> Some [ "little"; "big" ]
  | "optimize" ->
      Some [ "debug"; "release_safe"; "release_fast"; "release_small" ]
  | _ -> None

let stdlib_package_names =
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
    "process";
    "time";
    "thread";
    "sync";
    "backdrop";
    "testing";
    "debug";
    "sys";
  ]

let rec resolve env depth (e : Ast.expr) =
  if depth <= 0 then e
  else
    match e.edesc with
    | Ast.Expr_name [ id ] -> (
        match List.assoc_opt id.name env.consts with
        | Some init -> resolve env (depth - 1) init
        | None -> e)
    | _ -> e

let builtin_member env depth (e : Ast.expr) =
  match (resolve env depth e).edesc with
  | Ast.Expr_field ({ Ast.edesc = Ast.Expr_name [ id ]; _ }, member)
    when List.mem id.name env.aliases ->
      Some member.name
  | Ast.Expr_name [ id; member ] when List.mem id.name env.aliases ->
      Some member.name
  | _ -> None

let rec scalar target env mode depth (e : Ast.expr) =
  if depth <= 0 then None
  else
    let e = resolve env depth e in
    match builtin_member env depth e with
    | Some member -> (
        match member_value target member with
        | Some value ->
            if mode = Full || is_target_member member then
              Some (value, is_target_member member)
            else None
        | None -> None)
    | None -> (
        match e.edesc with
        | Ast.Expr_dot_shorthand id -> Some (id.name, false)
        | Ast.Expr_name path ->
            (* Only a type-variant path ([Color.Green],
               [builtin.Os.linux]) is a compile-time scalar. A
               module member ([mem.max_align]) or any other dotted
               name is a runtime value and must not fold to its
               last segment. *)
            let is_variant_path =
              match path with
              | head :: second :: _ ->
                  List.mem head.Ast.name env.aliases
                  || String.length second.Ast.name > 0
                     && second.Ast.name.[0] >= 'A'
                     && second.Ast.name.[0] <= 'Z'
              | _ -> false
            in
            if is_variant_path then
              match List.rev path with
              | last :: _ -> Some (last.name, false)
              | [] -> None
            else None
        | Ast.Expr_literal { Ast.ltext = text; _ } -> Some (text, false)
        | Ast.Expr_field (base, id) -> (
            (* Same rule for field syntax: [Color.Green] and
               [builtin.Os.linux] fold; [xs.len] and [state.offset]
               are runtime reads. A variant path is rooted at a
               builtin alias or passes through a capitalized type
               name; a runtime field chain does neither. *)
            let rec chain (e : Ast.expr) =
              match e.edesc with
              | Ast.Expr_name [ root ] -> Some (root.Ast.name, [])
              | Ast.Expr_name (root :: rest) ->
                  Some (root.Ast.name, List.map (fun i -> i.Ast.name) rest)
              | Ast.Expr_field (b, seg) -> (
                  match chain b with
                  | Some (root, segs) -> Some (root, segs @ [ seg.Ast.name ])
                  | None -> None)
              | _ -> None
            in
            let capitalized name =
              String.length name > 0 && name.[0] >= 'A' && name.[0] <= 'Z'
            in
            match chain base with
            | Some (root, segs)
              when List.mem root env.aliases || capitalized root
                   || List.exists capitalized segs ->
                Some (id.name, false)
            | _ -> None)
        | Ast.Expr_unary (Ast.Neg, x) -> (
            match scalar target env mode (depth - 1) x with
            | Some (value, target_fact) -> Some ("-" ^ value, target_fact)
            | None -> None)
        | _ -> (
            match eval_cond target env mode (depth - 1) e with
            | TTrue -> Some ("true", mode = Target_only)
            | TFalse -> Some ("false", mode = Target_only)
            | TUnknown -> None))

and eval_cond target env mode depth (e : Ast.expr) : tri =
  if depth <= 0 then TUnknown
  else
    let e = resolve env depth e in
    let eval = eval_cond target env mode (depth - 1) in
    match e.edesc with
    | Ast.Expr_binary (Ast.And, a, b) -> (
        match (eval a, eval b) with
        | TFalse, _ | _, TFalse -> TFalse
        | TTrue, TTrue -> TTrue
        | _ -> TUnknown)
    | Ast.Expr_binary (Ast.Or, a, b) -> (
        match (eval a, eval b) with
        | TTrue, _ | _, TTrue -> TTrue
        | TFalse, TFalse -> TFalse
        | _ -> TUnknown)
    | Ast.Expr_unary (Ast.Not, a) -> (
        match eval a with
        | TTrue -> TFalse
        | TFalse -> TTrue
        | TUnknown -> TUnknown)
    | Ast.Expr_binary
        (((Ast.Eq | Ast.Not_eq | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge) as op), a, b)
      -> (
        match
          ( scalar target env mode (depth - 1) a,
            scalar target env mode (depth - 1) b )
        with
        | Some (x, x_target), Some (y, y_target) -> (
            let invalid_variant =
              let check expr value =
                match builtin_member env depth expr with
                | Some member -> (
                    match valid_values member with
                    | Some values -> not (List.mem value values)
                    | None -> false)
                | None -> false
              in
              check a y || check b x
            in
            if invalid_variant then TUnknown
            else if mode = Target_only && not (x_target || y_target) then
              TUnknown
            else
              let result =
                match op with
                | Ast.Eq -> Some (x = y)
                | Ast.Not_eq -> Some (x <> y)
                | Ast.Lt | Ast.Le | Ast.Gt | Ast.Ge -> (
                    match (int_of_string_opt x, int_of_string_opt y) with
                    | Some xi, Some yi ->
                        Some
                          (match op with
                          | Ast.Lt -> xi < yi
                          | Ast.Le -> xi <= yi
                          | Ast.Gt -> xi > yi
                          | _ -> xi >= yi)
                    | _ -> None)
                | _ -> None
              in
              match result with
              | Some true -> TTrue
              | Some false -> TFalse
              | None -> TUnknown)
        | _ -> TUnknown)
    | Ast.Expr_call (f, args) -> (
        if is_unix_call env depth f args then
          if Target.is_unix target.os then TTrue else TFalse
        else
          match (resolve env depth f).edesc with
          | Ast.Expr_name [ id ] -> (
              match List.assoc_opt id.name env.helpers with
              | Some (params, body)
                when List.length params = List.length args
                     && List.for_all
                          (fun (a : Ast.arg) -> a.arg_name = None)
                          args ->
                  let env' =
                    {
                      env with
                      consts =
                        List.combine params
                          (List.map
                             (fun (a : Ast.arg) -> resolve env 32 a.arg_expr)
                             args)
                        @ env.consts;
                      helpers =
                        List.filter (fun (n, _) -> n <> id.name) env.helpers;
                    }
                  in
                  eval_cond target env' mode (depth - 1) body
              | _ -> TUnknown)
          | _ -> TUnknown)
    | Ast.Expr_literal { Ast.lkind = Ast.Lit_bool; ltext; _ } ->
        if mode = Full then if ltext = "true" then TTrue else TFalse
        else TUnknown
    | Ast.Expr_block { Ast.bstmts = [ { Ast.sdesc = Ast.Stmt_expr x; _ } ]; _ }
    | Ast.Expr_comptime
        { Ast.bstmts = [ { Ast.sdesc = Ast.Stmt_expr x; _ } ]; _ } ->
        eval x
    | _ -> TUnknown

and is_unix_call env depth (f : Ast.expr) args =
  args = []
  &&
  match (resolve env depth f).edesc with
  | Ast.Expr_field (receiver, is_unix_id) ->
      is_unix_id.name = "is_unix"
      && builtin_member env depth receiver = Some "os"
  | Ast.Expr_name [ id; os_id; is_unix_id ] ->
      List.mem id.name env.aliases
      && os_id.name = "os"
      && is_unix_id.name = "is_unix"
  | _ -> false

let eval_condition (target : Target.t) ~aliases (e : Ast.expr) =
  let env = { empty_env with aliases } in
  match eval_cond target env Target_only 32 e with
  | TTrue -> Some true
  | TFalse -> Some false
  | TUnknown -> None
