(** Self tail-call elimination: a direct call to the enclosing function in tail
    position becomes a jump back to a loop header split from the entry block,
    with the arguments stored into the parameter slots. Runs after flow and
    escape checks, so the checks see the program as written. Conservative:
    functions with defer/unwind edges, address-of, closures, or inline asm keep
    ordinary calls, as do mutual recursion and error-union propagation shapes.
*)

val eliminate : Mir.module_ -> Mir.module_
