let block_to_string (b : Mir.block) = Printf.sprintf "%s:" b.bname

let fn_to_string (f : Mir.fn) =
  String.concat "\n" (List.map block_to_string f.fblocks)

let module_to_string (m : Mir.module_) =
  String.concat "\n" (List.map fn_to_string m.mfns)
