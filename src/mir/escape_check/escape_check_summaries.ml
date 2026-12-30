module IntMap = Map.Make (Int)

(* Interprocedural provenance summaries for escape checking: which
   parameter indices may flow into a return value, an out-parameter,
   a module global, or an unknown callee. Symbolic source sets are
   propagated to a fixpoint over the module so summaries compose
   through intermediate functions. *)

type t = {
  summaries : int list Escape_summary.summaries;
  out_summaries : (int * int) list Escape_summary.summaries;
  global_summaries : int list Escape_summary.summaries;
  unknown_summaries : int list Escape_summary.summaries;
  scope_bodies : string list;
}

let compute (m : Mir.module_) =
  let tables = Escape_summary.compute m.Mir.mdecls m.Mir.mfns in
  let scope_bodies =
    List.concat_map
      (fun (fn : Mir.fn) ->
        let closure_names, fn_refs =
          List.fold_left
            (fun (closures, refs) (block : Mir.block) ->
              List.fold_left
                (fun (closures, refs) (instr : Mir.instr) ->
                  match (instr.Mir.idesc, instr.Mir.iresult) with
                  | Mir.Closure (name, _), Some result ->
                      (IntMap.add result.Mir.vid name closures, refs)
                  | (Mir.Fn_ref path | Mir.Fn_value path), Some result ->
                      ( IntMap.add result.Mir.vid (String.concat "." path)
                          closures,
                        IntMap.add result.Mir.vid path refs )
                  | _ -> (closures, refs))
                (closures, refs) block.Mir.binstrs)
            (IntMap.empty, IntMap.empty)
            fn.Mir.fblocks
        in
        List.concat_map
          (fun (block : Mir.block) ->
            List.filter_map
              (fun (instr : Mir.instr) ->
                match instr.Mir.idesc with
                | Mir.Call (callee, arg :: _, _)
                  when IntMap.find_opt callee.Mir.vid fn_refs
                       = Some [ "thread"; "scope" ] ->
                    IntMap.find_opt arg.Mir.vid closure_names
                | _ -> None)
              block.Mir.binstrs)
          fn.Mir.fblocks)
      m.Mir.mfns
  in
  {
    summaries = tables.ret;
    out_summaries = tables.out;
    global_summaries = tables.global;
    unknown_summaries = tables.unknown;
    scope_bodies;
  }

(* Closures handed directly to [thread.scope] or to the joined
 [thread.parallel_chunks] workers may capture a view; aggregate
 tuples that are spawn argument lists inside a scope are the
 scope-child argument form, not tuple storage. Argument values are
 traced through local slot stores and loads. *)
let exempt_and_spawn_args (fn : Mir.fn) =
  let fn_refs =
    List.fold_left
      (fun acc block ->
        List.fold_left
          (fun acc instr ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | (Mir.Fn_ref path | Mir.Fn_value path), Some result ->
                IntMap.add result.Mir.vid path acc
            | _ -> acc)
          acc block.Mir.binstrs)
      IntMap.empty fn.Mir.fblocks
  in
  let load_slot, slot_values, origins =
    List.fold_left
      (fun (loads, stores, origins) block ->
        List.fold_left
          (fun (loads, stores, origins) instr ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | Mir.Load slot, Some result ->
                (IntMap.add result.Mir.vid slot.Mir.sid loads, stores, origins)
            | Mir.Store (slot, v), _ ->
                let prev =
                  Option.value (IntMap.find_opt slot.Mir.sid stores) ~default:[]
                in
                ( loads,
                  IntMap.add slot.Mir.sid (v.Mir.vid :: prev) stores,
                  origins )
            | ( ( Mir.Convert (v, _)
                | Mir.Unwrap_error v
                | Mir.Unwrap_optional v
                | Mir.Extract (v, _) ),
                Some result ) ->
                (loads, stores, IntMap.add result.Mir.vid v.Mir.vid origins)
            | _ -> (loads, stores, origins))
          (loads, stores, origins) block.Mir.binstrs)
      (IntMap.empty, IntMap.empty, IntMap.empty)
      fn.Mir.fblocks
  in
  let rec resolve seen vid =
    if List.mem vid seen then [ vid ]
    else
      let from_slot =
        match IntMap.find_opt vid load_slot with
        | Some sid -> (
            match IntMap.find_opt sid slot_values with
            | Some vids -> List.concat_map (resolve (vid :: seen)) vids
            | None -> [])
        | None -> []
      in
      let from_origin =
        match IntMap.find_opt vid origins with
        | Some src -> resolve (vid :: seen) src
        | None -> []
      in
      vid :: (from_slot @ from_origin)
  in
  let arg_vids args =
    List.concat_map (fun (a : Mir.value) -> resolve [] a.Mir.vid) args
  in
  List.fold_left
    (fun (exempt, spawn) block ->
      List.fold_left
        (fun (exempt, spawn) instr ->
          match instr.Mir.idesc with
          | Mir.Call (callee, args, _) -> (
              match
                List.find_map
                  (fun vid -> IntMap.find_opt vid fn_refs)
                  (resolve [] callee.Mir.vid)
              with
              | Some [ "thread"; "scope" ] -> (arg_vids args @ exempt, spawn)
              | Some [ "thread"; "spawn" ] -> (exempt, arg_vids args @ spawn)
              | Some path
                when match List.rev path with
                     | last :: _ ->
                         last = "parallel_chunks"
                         || String.starts_with ~prefix:"parallel_chunks$" last
                     | [] -> false ->
                  (arg_vids args @ exempt, spawn)
              | _ -> (exempt, spawn))
          | _ -> (exempt, spawn))
        (exempt, spawn) block.Mir.binstrs)
    ([], []) fn.Mir.fblocks
