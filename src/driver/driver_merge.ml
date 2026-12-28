(* MIR module renaming/merging for imports. *)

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
  Va_mir.Mir_specialize.specialize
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
