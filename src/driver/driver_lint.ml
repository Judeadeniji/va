open Va_base
module Ast = Va_syntax.Ast

(* Lint entry points: every syntax-level producer for one file at
   the given levels, plus allow filtering for diagnostics from
   other passes. *)

let sort_diags diags =
  List.sort
    (fun (a : Diagnostic.t) (b : Diagnostic.t) ->
      compare
        (a.span.Span.start_off, a.code, a.message)
        (b.span.Span.start_off, b.code, b.message))
    diags

(* Every syntax-level lint for one file at [config] levels: the
   control-flow and style families, unused declarations, naming when
   opted in, and the allow bookkeeping itself. Type-level families
   (deprecated, redundant_cast, unreachable, legacy_method) arrive
   from their own passes and are leveled by the caller. *)
let lint_file_with config (file : Ast.file) external_diags =
  let tracker = Driver_lint_allow.create config file in
  (* Sequenced with lets: finalize reads the used flags the
     producers set, and argument evaluation order is not specified.
     External diagnostics (typechecker, MIR flow) are filtered
     through the same allow records before finalize, so an allow
     that silences one is used, not reported unused. *)
  let syntax = Driver_lint_walk.syntax_warnings config tracker file in
  let unused = Driver_unused.unused_warnings_of_file ~config ~tracker file in
  let naming = Driver_lint_naming.warnings config tracker file in
  let kept_external =
    List.filter
      (fun (d : Diagnostic.t) ->
        match Lint_family.of_code d.code with
        | Some family ->
            not
              (Driver_lint_allow.suppresses_at tracker d.span
                 family.Lint_family.fname)
        | None -> true)
      external_diags
  in
  let allow = Driver_lint_allow.finalize tracker in
  (sort_diags (syntax @ unused @ naming @ allow), kept_external)

let lint_file config file = fst (lint_file_with config file [])

let lint_warnings_of_file (file : Ast.file) =
  let config = Driver_lint_config.default in
  let tracker = Driver_lint_allow.create config file in
  sort_diags (Driver_lint_walk.syntax_warnings config tracker file)

let lint_warnings target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  lint_warnings_of_file file

let lint_source config target source =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  lint_file config file

let lint_source_with config target source external_diags =
  let file, _ = Va_syntax.Parser.parse_file_recover target source in
  lint_file_with config file external_diags
