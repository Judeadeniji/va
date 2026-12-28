(** Pratt expression parser (D-SYN-6 precedence) plus primary/postfix forms:
    literals, paths, calls, indexing/slicing, record/list literals, closures,
    [if]/[switch]/[while] expressions, intrinsics, [asm], [unsafe]/[comptime]
    blocks. *)

val parse_expr : Parser_state.parsers -> Parser_state.t -> int -> Ast.expr
(** [parse_expr ps st min_bp] parses operators binding at least as tightly as
    [min_bp]. Binding powers follow D-SYN-6: range 10, [||] 20, [&&] 30,
    comparison 40 (non-associative), [|] 50, [^] 60, [&] 70, shifts 80, additive
    90, multiplicative 100, unary operand 110, postfix tightest. *)
