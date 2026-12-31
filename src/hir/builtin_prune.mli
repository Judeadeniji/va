open Va_base

(** Dead-branch pruning (decision 0079 D3).

    Runs on the untyped AST before name resolution and typechecking. Every
    provably dead branch is removed. A branch skips type checking only when the
    target facts alone (os, arch, abi, endian, ptr_bits, through aliases and
    helpers) prove it cannot run; mixed conditions treat non-target parts as
    unknown. Branches dead for non-target reasons (constant flags,
    [builtin.optimize]) stay for checking under a literal condition and are
    removed by MIR folding. Conditions and switch case labels are always
    checked. Top-level [if] declarations proven by target facts are spliced
    here; the rest are spliced and dead-checked by the type checker. *)

val builtin_aliases : Va_syntax.Ast.file -> string list
(** Names bound to [@import("builtin")] at module level. *)

val eval_condition :
  Target.t -> aliases:string list -> Va_syntax.Ast.expr -> bool option
(** [Some b] when the target facts alone prove the condition:
    [builtin.os == .linux], [builtin.ptr_bits == 64], [builtin.os.is_unix()],
    combined with [!], [&&], [||]. Non-target parts are unknown. *)

val normalize_literal : Va_syntax.Ast.literal -> string
(** Canonical spelling of a literal for compile-time comparison, so alternate
    spellings of one value ([0b1010], [0xa], [10]) compare equal. Shared with
    MIR known-scrutinee folding. *)

val prune_expr :
  Target.t -> aliases:string list -> Va_syntax.Ast.expr -> Va_syntax.Ast.expr

val prune_item :
  Target.t ->
  aliases:string list ->
  Va_syntax.Ast.item ->
  Va_syntax.Ast.item list
(** One item, or the spliced declarations of a target-proven top-level [if]. *)

val prune_file : Target.t -> Va_syntax.Ast.file -> Va_syntax.Ast.file

val eval_full_condition :
  Target.t -> Va_syntax.Ast.file -> Va_syntax.Ast.expr -> bool option
(** [Some b] when the condition is provably [b] at compile time for any reason:
    target facts, [builtin.optimize], constant flags, aliases, and helpers. Used
    to splice top-level [if] declarations whose dead branch must still be
    checked. *)
