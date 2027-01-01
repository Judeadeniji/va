(* Self tail-call elimination.

   A block ending in a direct call to the enclosing function whose
   result is returned unchanged (or a void call followed by a bare
   return) is a tail call: nothing in this frame runs after it, so
   the frame can be reused. The entry block is split into a
   prologue (parameter slot allocas and stores) and a loop header
   holding the rest of the entry instructions; each tail site
   stores its already-evaluated arguments into the parameter slots
   and jumps to the header. Arguments are SSA values computed
   before the stores, so storing them in order cannot clobber an
   argument that has not been read yet. Slots are allocated and
   zero-initialized once by codegen in the entry block, and local
   declarations store their initializer (or zero) at the
   declaration point, so reusing slot storage across iterations
   matches a fresh call for every value the flow check proved
   initialized.

   What keeps ordinary calls, and why:
   - any unwind edge or Resume_panic block: a defer cleanup must
     run once per logical call, and looping would run it once;
   - Addr_of, Closure, or Asm anywhere in the function: a pointer
     or capture into this frame could be passed to the recursive
     call and would alias the reused slots instead of a fresh
     frame (escape analysis allows frame pointers passed down);
   - comptime parameters, variadic, extern, or thread-scope
     functions, and must-consume parameters: shapes whose calling
     convention or ownership transfer is not a plain slot store;
   - mutual recursion and calls whose result is inspected before
     returning (error-union propagation): not this pattern.

   A panic inside the loop unwinds the one reused frame; with no
   defers that is the same observable behavior as unwinding every
   recursive frame, except the backtrace shows the function once. *)

let fn_ref_names (fn : Mir.fn) =
  List.concat_map
    (fun (b : Mir.block) ->
      List.filter_map
        (fun (instr : Mir.instr) ->
          match (instr.Mir.idesc, instr.Mir.iresult) with
          | Mir.Fn_ref path, Some r when String.concat "." path = fn.Mir.fname
            ->
              Some r.Mir.vid
          | _ -> None)
        b.Mir.binstrs)
    fn.Mir.fblocks

let has_blocker (fn : Mir.fn) =
  List.exists
    (fun (b : Mir.block) ->
      (match b.Mir.bterm.Mir.tdesc with Mir.Resume_panic -> true | _ -> false)
      || List.exists
           (fun (instr : Mir.instr) ->
             instr.Mir.iunwind <> None
             ||
             match instr.Mir.idesc with
             | Mir.Addr_of _ | Mir.Closure _ | Mir.Asm _ -> true
             | _ -> false)
           b.Mir.binstrs)
    fn.Mir.fblocks

(* The parameter slots, from the entry prologue: one alloca/store
   pair per parameter, in order. [None] when the prologue is not
   exactly that shape. *)
let param_slots (fn : Mir.fn) (entry : Mir.block) =
  let rec take params instrs acc =
    match (params, instrs) with
    | [], rest -> Some (List.rev acc, rest)
    | (p : Mir.value) :: params, alloca :: store :: rest -> (
        match (alloca.Mir.idesc, store.Mir.idesc) with
        | Mir.Alloca slot, Mir.Store (slot', v)
          when slot.Mir.sid = slot'.Mir.sid && v.Mir.vid = p.Mir.vid ->
            take params rest (slot :: acc)
        | _ -> None)
    | _ -> None
  in
  take fn.Mir.fparams entry.Mir.binstrs []

let tail_call_args self_vids (block : Mir.block) =
  match List.rev block.Mir.binstrs with
  | last :: _ -> (
      match (last.Mir.idesc, last.Mir.iresult, block.Mir.bterm.Mir.tdesc) with
      | ( Mir.Call (callee, args, Mir.Call_direct),
          Some result,
          Mir.Return (Some returned) )
        when List.mem callee.Mir.vid self_vids
             && returned.Mir.vid = result.Mir.vid ->
          Some (last, args)
      | Mir.Call (callee, args, Mir.Call_direct), _, Mir.Return None
        when List.mem callee.Mir.vid self_vids ->
          Some (last, args)
      | _ -> None)
  | [] -> None

let eliminate_fn mc decls module_name (fn : Mir.fn) =
  if
    (not fn.Mir.fhas_body) || fn.Mir.fextern <> None || fn.Mir.fvariadic
    || fn.Mir.fscope || fn.Mir.fcomptime <> []
    || List.exists
         (fun (p : Mir.value) ->
           Flow_check_mc.must_consume_in mc decls module_name p.Mir.vty)
         fn.Mir.fparams
    || has_blocker fn
  then fn
  else
    match fn.Mir.fblocks with
    | [] -> fn
    | entry :: rest_blocks -> (
        let entry_targeted =
          List.exists
            (fun (b : Mir.block) ->
              List.mem entry.Mir.bid (Mir.successors b.Mir.bterm.Mir.tdesc))
            fn.Mir.fblocks
        in
        if entry_targeted then fn
        else
          match param_slots fn entry with
          | None -> fn
          | Some (slots, header_instrs) ->
              let self_vids = fn_ref_names fn in
              let sites =
                List.filter_map
                  (fun (b : Mir.block) ->
                    match tail_call_args self_vids b with
                    | Some (last, args)
                      when List.length args = List.length slots ->
                        Some (b.Mir.bid, last, args)
                    | _ -> None)
                  fn.Mir.fblocks
              in
              if sites = [] then fn
              else
                let header_bid =
                  1
                  + List.fold_left
                      (fun m (b : Mir.block) -> max m b.Mir.bid)
                      0 fn.Mir.fblocks
                in
                let prologue_count = 2 * List.length slots in
                let prologue =
                  List.filteri (fun i _ -> i < prologue_count) entry.Mir.binstrs
                in
                let entry' =
                  {
                    entry with
                    Mir.binstrs = prologue;
                    bterm =
                      {
                        Mir.tdesc = Mir.Jump (header_bid, []);
                        tspan = entry.Mir.bterm.Mir.tspan;
                      };
                  }
                in
                let header =
                  {
                    Mir.bid = header_bid;
                    bname = "tail.loop";
                    bparams = [];
                    binstrs = header_instrs;
                    bterm = entry.Mir.bterm;
                  }
                in
                let rewrite (b : Mir.block) =
                  match
                    List.find_opt (fun (bid, _, _) -> bid = b.Mir.bid) sites
                  with
                  | None -> b
                  | Some (_, last, args) ->
                      let stores =
                        List.map2
                          (fun slot arg ->
                            {
                              Mir.iresult = None;
                              idesc = Mir.Store (slot, arg);
                              ispan = last.Mir.ispan;
                              iunwind = None;
                            })
                          slots args
                      in
                      let instrs =
                        List.filter (fun instr -> instr != last) b.Mir.binstrs
                        @ stores
                      in
                      {
                        b with
                        Mir.binstrs = instrs;
                        bterm =
                          {
                            Mir.tdesc = Mir.Jump (header_bid, []);
                            tspan = b.Mir.bterm.Mir.tspan;
                          };
                      }
                in
                {
                  fn with
                  Mir.fblocks = entry' :: header :: List.map rewrite rest_blocks;
                })

let eliminate (m : Mir.module_) =
  {
    m with
    Mir.mfns =
      List.map
        (eliminate_fn m.Mir.mmust_consume m.Mir.mdecls m.Mir.mname)
        m.Mir.mfns;
  }
