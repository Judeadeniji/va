open Typeck_state
open Typeck_expr_common

(* The [builtin] fact surface in name position: enum types and
   variants, [os.is_unix], string-fact lengths, and the plain
   diagnostics for the renamed [mode]/[BuildMode] spellings. Fact
   members themselves ([builtin.os] and friends) go through the
   ordinary module-member table, so this returns [None] for them.
   HIR names are canonical ([builtin] first) whatever alias the
   source used, so MIR lowering materializes facts without knowing
   the alias. *)
let check_path ctx rest span =
  let names = "builtin" :: rest in
  let invalid () = mk Hir.Ty_invalid (Hir.Expr_name names) span in
  match rest with
  | [ "mode" ] ->
      error ctx "E0202" span
        "`builtin.mode` does not exist. Use `builtin.optimize`, which is one \
         of `builtin.Optimize.debug`, `release_safe`, `release_fast`, or \
         `release_small`. The `--mode` command line flag keeps its name";
      Some (invalid ())
  | [ "BuildMode" ] | [ "BuildMode"; _ ] ->
      error ctx "E0202" span
        "`builtin.BuildMode` does not exist. Use `builtin.Optimize`, for \
         example `builtin.Optimize.debug`";
      Some (invalid ())
  | [ type_name ] when List.mem type_name builtin_type_names ->
      Some (mk Hir.Ty_type (Hir.Expr_name names) span)
  | [ "os"; "is_unix" ] ->
      Some
        (mk
           (Hir.Ty_fn
              {
                Hir.params = [];
                ret = Hir.Ty_bool;
                variadic = false;
                comptime_params = [];
              })
           (Hir.Expr_name names) span)
  | [ ("compiler_version" | "target_name"); "len" ] ->
      Some (mk (Hir.Ty_int Hir.Usize) (Hir.Expr_name names) span)
  | [ type_name; variant ] -> (
      match builtin_variants [ "builtin"; type_name ] with
      | Some variants ->
          if List.mem variant variants then
            Some
              (mk
                 (Hir.Ty_named [ "builtin"; type_name ])
                 (Hir.Expr_name names) span)
          else (
            error ctx "E0203" span
              ("`" ^ variant ^ "` is not a variant of builtin." ^ type_name
             ^ ". The variants are: "
              ^ String.concat ", " variants);
            Some (invalid ()))
      | None ->
          error ctx "E0202" span
            ("module `builtin` has no type `" ^ type_name
           ^ "`. The builtin types are: "
            ^ String.concat ", " builtin_type_names);
          Some (invalid ()))
  | _ -> None
