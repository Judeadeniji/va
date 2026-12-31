let default_target = Va_base.Target.default

let windows_target =
  {
    Va_base.Target.default with
    Va_base.Target.os = Va_base.Target.Windows;
    abi = Va_base.Target.Abi_none;
  }

let fail_with diags =
  failwith (String.concat "; " (List.map Va_base.Diagnostic.show diags))

let parse_expr_exn ?(target = default_target) source =
  match Va_syntax.parse_expr target source with
  | Ok expr -> expr
  | Error diags -> fail_with diags

let parse_file_exn ?(target = default_target) source =
  match Va_syntax.parse_file target source with
  | Ok file -> file
  | Error diags -> fail_with diags

let parse_stmt_exn ?(target = default_target) source =
  match Va_syntax.parse_stmt target source with
  | Ok stmt -> stmt
  | Error diags -> fail_with diags

let parse_type_exn ?(target = default_target) source =
  match Va_syntax.Parser.parse_type target source with
  | Ok ty -> ty
  | Error diags -> fail_with diags

let parse_errors ?(target = default_target) source =
  snd (Va_syntax.Parser.parse_file_recover target source)

let print_expr source =
  print_endline (Va_syntax.Ast_pp.expr_to_string (parse_expr_exn source))

let print_file source =
  print_endline (Va_syntax.Ast_pp.file_to_string (parse_file_exn source))

let print_type source =
  print_endline (Va_syntax.Ast_pp.type_to_string (parse_type_exn source))

let print_parse_errors source =
  match parse_errors source with
  | [] -> print_endline "ok"
  | diags ->
      List.iter
        (fun d ->
          Printf.printf "%s: %s\n" d.Va_base.Diagnostic.code
            d.Va_base.Diagnostic.message)
        diags

let hir_of_string ~target source =
  match Va_hir.lower_module ~target source with
  | Ok hir -> hir
  | Error diags -> fail_with diags

let hir_errors ~target source =
  match Va_hir.lower_module ~target source with
  | Ok _ -> []
  | Error diags -> diags

let print_diagnostics diags =
  match diags with
  | [] -> print_endline "ok"
  | _ ->
      List.iter
        (fun d ->
          Printf.printf "%s: %s\n" d.Va_base.Diagnostic.code
            d.Va_base.Diagnostic.message)
        diags

let print_hir ?(target = default_target) source =
  match Va_hir.lower_module ~target source with
  | Ok hir -> print_endline (Va_hir.Hir_pp.module_to_string hir)
  | Error diags -> print_diagnostics diags

let print_hir_errors ?(target = default_target) source =
  print_diagnostics (hir_errors ~target source)

let hir_errors_named ?(target = default_target) ~name source =
  match Va_hir.lower_module ~target ~name source with
  | Ok _ -> []
  | Error diags -> diags

let print_hir_errors_named ?(target = default_target) ~name source =
  print_diagnostics (hir_errors_named ~target ~name source)

let mir_of_string ~target source =
  let hir = hir_of_string ~target source in
  match Va_mir.lower_module ~target hir with
  | Ok mir -> mir
  | Error diags -> fail_with diags

let mir_errors ~target source =
  let hir = hir_of_string ~target source in
  match Va_mir.lower_module_with_warnings ~target hir with
  | Ok (_, warnings) ->
      (* Enforced lints such as unreachable code travel in the
         warning channel with error severity. *)
      List.filter
        (fun (d : Va_base.Diagnostic.t) ->
          d.severity = Va_base.Diagnostic.Error)
        warnings
  | Error diags -> diags

let llvm_ir_of_string ~target source =
  mir_of_string ~target source |> Va_codegen.emit_module ~target

let print_mir ?(target = default_target) source =
  match Va_hir.lower_module ~target source with
  | Error diags -> print_diagnostics diags
  | Ok hir -> (
      match Va_mir.lower_module ~target hir with
      | Ok mir -> print_endline (Va_mir.Mir_pp.module_to_string mir)
      | Error diags -> print_diagnostics diags)

let print_mir_errors ?(target = default_target) source =
  match Va_hir.lower_module ~target source with
  | Error diags -> print_diagnostics diags
  | Ok hir -> (
      match Va_mir.lower_module_with_warnings ~target hir with
      | Ok (_, warnings) -> (
          match
            List.filter
              (fun (d : Va_base.Diagnostic.t) ->
                d.severity = Va_base.Diagnostic.Error)
              warnings
          with
          | [] -> print_endline "ok"
          | diags -> print_diagnostics diags)
      | Error diags -> print_diagnostics diags)

let print_mir_unchecked ?(target = default_target) source =
  match Va_hir.lower_module ~target source with
  | Error diags -> print_diagnostics diags
  | Ok hir ->
      print_endline
        (Va_mir.Mir_pp.module_to_string
           (Va_mir.Lower_hir.lower_module target hir))
