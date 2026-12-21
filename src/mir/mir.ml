type value = { vname : string }

type instr = Placeholder

type block = { bname : string; binstrs : instr list }

type fn = { fname : string; fblocks : block list }

type module_ = { mfns : fn list }
