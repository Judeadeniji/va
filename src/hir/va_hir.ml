module Hir = Hir
module Builtin_prune = Builtin_prune
module Name_res = Name_res
module Typeck = Typeck
module Hir_pp = Hir_pp

let lower_file ~target ~name file = Typeck.lower_file ~target ~name file

let lower_module ~target ?(name = "main") source =
  match Va_syntax.Parser.parse_file_recover target source with
  | _, (_ :: _ as diags) -> Error diags
  | file, [] -> Typeck.lower_file ~target ~name file

let lower_expr ~target source =
  match Va_syntax.Parser.parse_expr_recover target source with
  | _, (_ :: _ as diags) -> Error diags
  | expr, [] -> Typeck.lower_expr ~target expr

let members_of_module (m : Hir.module_) =
  List.filter_map
    (fun (item : Hir.item) ->
      match item.Hir.idesc with
      | Hir.Item_fn { fname; fparams; fret; fvariadic; fvis; _ } ->
          Some
            ( fname,
              Hir.Ty_fn
                {
                  Hir.params =
                    List.map
                      (fun (p : Hir.param) ->
                        (p.Hir.pname, p.Hir.pty, p.Hir.prest))
                      fparams;
                  ret = fret;
                  variadic = fvariadic;
                  comptime_params =
                    List.filter_map
                      (fun (p : Hir.param) ->
                        if p.Hir.pcomptime then p.Hir.pname else None)
                      fparams;
                },
              fvis )
      | Hir.Item_binding { bpattern; bty; bvis; _ } -> (
          match bpattern.Hir.pdesc with
          | Hir.Pat_name n -> Some (n, bty, bvis)
          | _ -> None)
      | Hir.Item_struct { sname; svis; _ } -> Some (sname, Hir.Ty_type, svis)
      | Hir.Item_enum { ename; evis; _ } -> Some (ename, Hir.Ty_type, evis)
      | Hir.Item_type_alias { tname; tvis; _ } -> Some (tname, Hir.Ty_type, tvis)
      | Hir.Item_test _ | Hir.Item_pruned | Hir.Item_invalid -> None)
    m.Hir.mitems

let lower_module_with_imports ~target ?(name = "main") ~imports source =
  match Va_syntax.Parser.parse_file_recover target source with
  | _, (_ :: _ as diags) -> Error diags
  | file, [] ->
      let user_modules =
        List.map (fun (path, m) -> (path, members_of_module m)) imports
      in
      let imported_structs =
        List.concat_map
          (fun (_, m) ->
            List.filter_map
              (fun (item : Hir.item) ->
                match item.Hir.idesc with
                | Hir.Item_struct { sname; sfields; _ } -> Some (sname, sfields)
                | _ -> None)
              m.Hir.mitems)
          imports
      in
      let imported_enums =
        List.concat_map
          (fun (_, m) ->
            List.filter_map
              (fun (item : Hir.item) ->
                match item.Hir.idesc with
                | Hir.Item_enum { ename; evis; eerror; evariants; _ } ->
                    Some (ename, eerror, evariants, evis)
                | _ -> None)
              m.Hir.mitems)
          imports
      in
      let imported_aliases =
        List.concat_map
          (fun (_, m) ->
            List.filter_map
              (fun (item : Hir.item) ->
                match item.Hir.idesc with
                | Hir.Item_type_alias { tname; tvis; tty } ->
                    Some (tname, tty, tvis)
                | _ -> None)
              m.Hir.mitems)
          imports
      in
      Typeck.lower_file ~target ~name ~user_modules ~imported_structs
        ~imported_enums ~imported_aliases file
