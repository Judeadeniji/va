open Va_base
open Va_hir

(* Reachability (D-CTL-7): one diagnostic per unreachable region. *)

let unreachable_diags target (fn : Mir.fn) =
  let blocks_by_id = List.map (fun b -> (b.Mir.bid, b)) fn.Mir.fblocks in
  (* Reachability (D-CTL-7). A [never] expression terminates its
     block in lowering, so code after [panic(...)], a [never] call,
     [return], [break], or [continue] lands in blocks no edge
     reaches. A branch on a literal condition only reaches the taken
     side, which is what makes code after [while true { }] with no
     [break] unreachable. *)
  let successors_of block =
    let term = block.Mir.bterm in
    let edges =
      match term.Mir.tdesc with
      | Mir.Branch (cond, t, _, e, _) -> (
          let literal =
            List.find_map
              (fun instr ->
                match (instr.Mir.idesc, instr.Mir.iresult) with
                | Mir.Const (Hir.Lit_bool, text), Some result
                  when result.Mir.vid = cond.Mir.vid ->
                    Some text
                | _ -> None)
              block.Mir.binstrs
          in
          match literal with
          | Some "true" -> [ t ]
          | Some "false" -> [ e ]
          | _ -> [ t; e ])
      | _ -> Mir.successors term.Mir.tdesc
    in
    edges @ List.filter_map (fun i -> i.Mir.iunwind) block.Mir.binstrs
  in
  let reachable = ref [] in
  let rec visit bid =
    if not (List.mem bid !reachable) then (
      reachable := bid :: !reachable;
      match List.assoc_opt bid blocks_by_id with
      | None -> ()
      | Some block -> List.iter visit (successors_of block))
  in
  (match fn.Mir.fblocks with entry :: _ -> visit entry.Mir.bid | [] -> ());
  let is_reachable block = List.mem block.Mir.bid !reachable in
  (* One diagnostic per unreachable region: group connected
     unreachable blocks (following terminator and unwind edges) so a
     dead [if]/[switch]/loop body does not cascade, and span the
     region from its first to its last meaningful instruction. *)
  let meaningful instr =
    match instr.Mir.idesc with
    | Mir.Zero _ | Mir.Alloca _ | Mir.Convert _ | Mir.Fn_ref _ | Mir.Fn_value _
    | Mir.Store _ | Mir.Make_optional _ | Mir.Make_error_union _ ->
        false
    | _ -> true
  in
  let cause_of first_span =
    (* The diverging terminator nearest before the region, with no
       reachable instruction between it and the region, names why
       the region is dead. Anything else gets no cause note rather
       than a guessed one. *)
    let reachable_between lo hi =
      List.exists
        (fun block ->
          is_reachable block
          && List.exists
               (fun instr ->
                 instr.Mir.ispan.Va_base.Span.start_off >= lo
                 && instr.Mir.ispan.Va_base.Span.start_off < hi)
               block.Mir.binstrs)
        fn.Mir.fblocks
    in
    let candidates =
      List.filter_map
        (fun block ->
          if not (is_reachable block) then None
          else
            let term = block.Mir.bterm in
            if
              term.Mir.tspan.Va_base.Span.file_id < 0
              || term.Mir.tspan.Va_base.Span.end_off
                 > first_span.Va_base.Span.start_off
            then None
            else
              match term.Mir.tdesc with
              | Mir.Return _ ->
                  Some
                    ( term.Mir.tspan,
                      "the return above leaves the function, so "
                      ^ "nothing after it in this block runs" )
              | Mir.Trap Mir.Trap_unreachable ->
                  Some
                    ( term.Mir.tspan,
                      "the unreachable above never falls through, so "
                      ^ "nothing after it in this block runs" )
              | Mir.Trap _ ->
                  Some
                    ( term.Mir.tspan,
                      "the expression above never returns, so nothing "
                      ^ "after it in this block runs" )
              | Mir.Jump _ | Mir.Branch _ | Mir.Switch _ | Mir.Resume_panic ->
                  None)
        fn.Mir.fblocks
    in
    match
      List.sort
        (fun (a, _) (b, _) ->
          compare b.Va_base.Span.start_off a.Va_base.Span.start_off)
        candidates
    with
    | (cause_span, label) :: _
      when not
             (reachable_between cause_span.Va_base.Span.end_off
                first_span.Va_base.Span.start_off) ->
        Some (cause_span, label)
    | _ -> None
  in
  let grouped = ref [] in
  let diags =
    List.concat_map
      (fun block ->
        if is_reachable block || List.mem block.Mir.bid !grouped then []
        else
          let component = ref [] in
          let rec collect bid =
            if (not (List.mem bid !component)) && not (List.mem bid !reachable)
            then (
              component := bid :: !component;
              match List.assoc_opt bid blocks_by_id with
              | None -> ()
              | Some b -> List.iter collect (successors_of b))
          in
          collect block.Mir.bid;
          grouped := !component @ !grouped;
          let instrs =
            List.concat_map
              (fun b ->
                if List.mem b.Mir.bid !component then
                  List.filter meaningful b.Mir.binstrs
                else [])
              fn.Mir.fblocks
          in
          match instrs with
          | [] -> []
          | first :: _ ->
              let span =
                List.fold_left
                  (fun (acc : Va_base.Span.t) instr ->
                    if instr.Mir.ispan.Va_base.Span.file_id = acc.file_id then
                      {
                        acc with
                        Va_base.Span.end_off =
                          max acc.end_off instr.Mir.ispan.Va_base.Span.end_off;
                      }
                    else acc)
                  first.Mir.ispan instrs
              in
              let secondary =
                match cause_of first.Mir.ispan with
                | Some (cause_span, label)
                  when cause_span.Va_base.Span.file_id >= 0 ->
                    [ (cause_span, label) ]
                | _ -> []
              in
              let message = "unreachable code: this can never run" in
              [
                (match target.Target.optimize with
                | Target.Debug ->
                    Diagnostic.warning ~code:"W0503" ~span ~secondary message
                | Target.Release_safe | Target.Release_fast
                | Target.Release_small ->
                    Diagnostic.error ~code:"E0503" ~span ~secondary message);
              ])
      fn.Mir.fblocks
  in
  diags
