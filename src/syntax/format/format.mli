(** Canonical AST formatter (D-SYN-8): 4-space indentation, 100-column soft
    limit, one statement per line, comments and doc comments preserved by span,
    string/raw/fenced literals verbatim. Formatting is idempotent. *)

open Va_base

val format_source : Target.t -> string -> (string, Diagnostic.t list) result

(** [format_source target source] parses [source] and pretty-prints the AST.
    There is no line-formatter fallback: every construct the parser accepts is
    represented in the AST, including [extern "c" fn(...)] callback types,
    [pub test], and empty record literals. [Error diags] means the source does
    not parse (or, defensively, could not be printed faithfully) and must be
    left untouched. *)
