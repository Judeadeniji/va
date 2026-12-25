let default_target = Va_base.Target.default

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

let hir_of_string ~target source =
  match Va_hir.lower_module ~target source with
  | Ok hir -> hir
  | Error diags -> fail_with diags

let mir_of_string ~target source =
  let hir = hir_of_string ~target source in
  match Va_mir.lower_module ~target hir with
  | Ok mir -> mir
  | Error diags -> fail_with diags

let mir_errors ~target source =
  let hir = hir_of_string ~target source in
  match Va_mir.lower_module ~target hir with
  | Ok _ -> []
  | Error diags -> diags

let llvm_ir_of_string ~target source =
  mir_of_string ~target source |> Va_codegen.emit_module ~target
