open Va_mir

let instr_to_ll = function Mir.Ret_const n -> Printf.sprintf "  ret i32 %Ld" n

let block_to_ll (b : Mir.block) =
  Printf.sprintf "%s:\n%s" b.bname
    (String.concat "\n" (List.map instr_to_ll b.binstrs))

let fn_to_ll (f : Mir.fn) =
  Printf.sprintf "define i32 @%s() {\n%s\n}\n" f.fname
    (String.concat "\n" (List.map block_to_ll f.fblocks))

let emit_module ~(target : Va_base.Target.t) (m : Mir.module_) =
  let header =
    Printf.sprintf "target triple = %S\n\n" (Va_base.Target.triple target)
  in
  let body = String.concat "\n" (List.map fn_to_ll m.mfns) in
  header ^ body ^ "\n" ^ Llvm_emit_start.emit target
