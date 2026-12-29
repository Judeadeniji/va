open Typeck_state
open Typeck_sync_types

(* See Typeck_sync_types for the #[synchronized] validation rules. *)

let fn_infos items =
  List.filter_map
    (fun (item : Hir.item) ->
      match item.idesc with
      | Hir.Item_fn { fname; fvis; fparams; fret; fextern; fbody; _ } ->
          Some
            {
              fname;
              fvis;
              fparams =
                List.map (fun (p : Hir.param) -> (p.pname, p.pty)) fparams;
              fret;
              fextern;
              fbody;
              fspan = item.ispan;
            }
      | Hir.Item_struct _ | Hir.Item_enum _ | Hir.Item_type_alias _
      | Hir.Item_binding _ | Hir.Item_test _ | Hir.Item_pruned
      | Hir.Item_invalid ->
          None)
    items

let validate ctx items =
  let sync_structs =
    List.filter_map
      (fun (item : Hir.item) ->
        match item.idesc with
        | Hir.Item_struct { sname; sfields; ssynchronized = true; _ } ->
            Some (sname, sfields, item.ispan)
        | Hir.Item_struct _ | Hir.Item_fn _ | Hir.Item_enum _
        | Hir.Item_type_alias _ | Hir.Item_binding _ | Hir.Item_test _
        | Hir.Item_pruned | Hir.Item_invalid ->
            None)
      items
  in
  if sync_structs = [] then ()
  else
    let fns = fn_infos items in
    let var_globals =
      List.filter_map
        (fun (item : Hir.item) ->
          match item.idesc with
          | Hir.Item_binding
              {
                bkind = Hir.Bind_var;
                bpattern = { pdesc = Hir.Pat_name n; _ };
                _;
              } ->
              Some n
          | _ -> None)
        items
    in
    List.iter
      (fun (sname, sfields, sspan) ->
        List.iter
          (fun (f : Hir.field) ->
            if f.fvis <> Hir.Private then
              error ctx "E0516" f.fspan
                ("#[synchronized] type `" ^ sname ^ "` has a public field `"
               ^ f.fname
               ^ "`: every field of a synchronized type must be private, so no \
                  safe code can reach its internal state directly"))
          sfields;
        let is_this_ty ty =
          match ty with
          | Hir.Ty_named [ name ] -> name = sname
          | Hir.Ty_named [ module_name; name ] ->
              module_name = ctx.module_name && name = sname
          | _ -> false
        in
        let takes_this fn =
          fn.fvis <> Hir.Private
          && List.exists (fun (_, ty) -> is_this_ty ty) fn.fparams
        in
        List.iter
          (fun fn ->
            if takes_this fn then
              let display =
                match fn.fparams with
                | (Some "self", _) :: _ ->
                    let suffix_prefix =
                      (* owned_backdrop_close displays as close *)
                      match String.rindex_opt fn.fname '_' with
                      | Some i when fn.fvis = Hir.Pub_package ->
                          String.sub fn.fname (i + 1)
                            (String.length fn.fname - i - 1)
                      | _ -> fn.fname
                    in
                    sname ^ "." ^ suffix_prefix
                | _ -> fn.fname
              in
              let reject reason =
                error ctx "E0516" fn.fspan
                  ("method `" ^ display ^ "` breaks #[synchronized] type `"
                 ^ sname ^ "`: " ^ reason
                 ^ ". The type loses its internally synchronized \
                    classification until the method is fixed; there is no \
                    grandfathering")
              in
              if
                List.exists
                  (fun (_, ty) ->
                    match ty with
                    | Hir.Ty_pointer inner -> is_this_ty inner
                    | _ -> false)
                  fn.fparams
              then
                reject
                  "it takes a pointer to the handle, a reference into a \
                   caller's slot that other threads could alias"
              else if exposes ctx [] fn.fret then
                reject
                  "it returns a pointer, slice, or reference into internal \
                   state"
              else
                match fn.fbody with
                | None -> reject "it has no body the compiler can classify"
                | Some body -> (
                    let tainted =
                      List.filter_map
                        (fun (pname, ty) ->
                          if is_this_ty ty then pname else None)
                        fn.fparams
                    in
                    try
                      Typeck_sync_walk.walk_block
                        {
                          ctx;
                          fns;
                          var_globals;
                          tainted;
                          params = param_names fn;
                          visited = [ fn.fname ];
                        }
                        body
                    with Unclassifiable reason ->
                      reject
                        ("the compiler cannot classify it as internally \
                          synchronized or touching no shared state, because "
                       ^ reason)))
          fns;
        ignore sspan)
      sync_structs
