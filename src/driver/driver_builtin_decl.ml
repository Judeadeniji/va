(* The expected surface mirrors the typechecker's closed builtin
   tables (typeck_expr_common.builtin_variants and
   typeck_stdlib.builtin_member_ty). Variant order is runtime tag
   order, so it is part of the contract checked here. *)
let expected_enums =
  [
    ("Os", [ "linux"; "macos"; "windows"; "freebsd"; "wasi"; "freestanding" ]);
    ("Arch", [ "x86_64"; "aarch64"; "riscv64"; "x86"; "arm"; "wasm32" ]);
    ("Abi", [ "gnu"; "musl"; "msvc"; "none" ]);
    ("Endian", [ "little"; "big" ]);
    ("Optimize", [ "debug"; "release_safe"; "release_fast"; "release_small" ]);
  ]

let expected_consts =
  [
    ("os", "Os");
    ("arch", "Arch");
    ("abi", "Abi");
    ("endian", "Endian");
    ("optimize", "Optimize");
    ("ptr_bits", "u8");
    ("compiler_version", "str");
    ("target_name", "str");
  ]

let is_pub = function Va_syntax.Ast.Pub -> true | _ -> false

let ty_name (ty : Va_syntax.Ast.ty) =
  match ty.tdesc with Va_syntax.Ast.Ty_name [ id ] -> Some id.name | _ -> None

let collect (file : Va_syntax.Ast.file) =
  List.fold_left
    (fun (enums, consts, others) (item : Va_syntax.Ast.item) ->
      match item.idesc with
      | Va_syntax.Ast.Item_enum { ename; evis; evariants; _ } when is_pub evis
        ->
          ( ( ename.name,
              List.map
                (fun (v : Va_syntax.Ast.variant) -> v.vname.name)
                evariants )
            :: enums,
            consts,
            others )
      | Va_syntax.Ast.Item_binding
          {
            bkind = Va_syntax.Ast.Bind_const;
            bpattern = { pat_desc = Va_syntax.Ast.Pat_name id; _ };
            bty = Some ty;
            bvis;
            _;
          }
        when is_pub bvis -> (
          match ty_name ty with
          | Some name -> (enums, (id.name, name) :: consts, others)
          | None -> (enums, consts, id.name :: others))
      | _ -> (enums, consts, "an unexpected declaration" :: others))
    ([], [], []) file.fitems

let mismatch path what expected found =
  Error
    (Printf.sprintf
       "error: %s does not match the builtin surface the compiler generates: \
        %s should be [%s], found [%s]. Fix the declaration file; builtin \
        values are compiler-filled and the file only declares their shape"
       path what
       (String.concat ", " expected)
       (String.concat ", " found))

let validate ~target ~path =
  match
    try Ok (In_channel.with_open_bin path In_channel.input_all)
    with Sys_error msg -> Error msg
  with
  | Error _ as e -> e
  | Ok source -> (
      match Va_syntax.parse_file target source with
      | Error _ ->
          Error
            (Printf.sprintf
               "error: %s does not parse as VA source. Fix the builtin \
                declaration file"
               path)
      | Ok file ->
          let enums, consts, others = collect file in
          let enums = List.rev enums and consts = List.rev consts in
          if others <> [] then
            mismatch path "declarations"
              (List.map fst expected_enums @ List.map fst expected_consts)
              (List.map fst enums @ List.map fst consts @ List.rev others)
          else if enums <> expected_enums then
            mismatch path "enum types and variants"
              (List.concat_map
                 (fun (n, vs) -> List.map (fun v -> n ^ "." ^ v) vs)
                 expected_enums)
              (List.concat_map
                 (fun (n, vs) -> List.map (fun v -> n ^ "." ^ v) vs)
                 enums)
          else if consts <> expected_consts then
            mismatch path "constants"
              (List.map (fun (n, t) -> n ^ ": " ^ t) expected_consts)
              (List.map (fun (n, t) -> n ^ ": " ^ t) consts)
          else Ok ())
