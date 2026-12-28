open Va_mir

(* Phase 3 placeholder: real MIR -> LLVM lowering is Phase 4. Until
   then, emit the Phase 0 walking skeleton shape: [main] returning its
   constant return value when traceable, else 0. Never emits LLVM
   [unreachable]/[poison]/[undef]/[nsw]/[nuw]/fast-math (D-CMP-3). *)

let const_return (f : Mir.fn) =
  let consts =
    List.concat_map
      (fun block ->
        List.filter_map
          (fun instr ->
            match (instr.Mir.idesc, instr.Mir.iresult) with
            | Mir.Const (_, text), Some result -> Some (result.Mir.vid, text)
            | _ -> None)
          block.Mir.binstrs)
      f.Mir.fblocks
  in
  List.find_map
    (fun block ->
      match block.Mir.bterm.Mir.tdesc with
      | Mir.Return (Some v) -> List.assoc_opt v.Mir.vid consts
      | _ -> None)
    f.Mir.fblocks

let fn_to_ll (f : Mir.fn) =
  let value = Option.value (const_return f) ~default:"0" in
  Printf.sprintf "define i32 @%s() {\nentry:\n  ret i32 %s\n}\n" f.Mir.fname
    value

let emit_module ~(target : Va_base.Target.t) (m : Mir.module_) =
  let header =
    Printf.sprintf "target triple = %S\n\n" (Va_base.Target.triple target)
  in
  let mains = List.filter (fun f -> f.Mir.fname = "main") m.Mir.mfns in
  let body = String.concat "\n" (List.map fn_to_ll mains) in
  header ^ body ^ "\n" ^ Llvm_emit_start.emit target
