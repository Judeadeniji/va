type value = { vname : string }

type instr = Ret_const of int64

type block = { bname : string; binstrs : instr list }

type fn = { fname : string; fblocks : block list }

type module_ = { mfns : fn list }
