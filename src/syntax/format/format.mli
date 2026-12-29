(** Canonical AST formatter (D-SYN-8): 4-space indentation, 100-column soft
    limit, one statement per line, comments and doc comments preserved by span,
    string/raw/fenced literals verbatim. Formatting is idempotent. *)

open Va_base

val format_source :
  Target.t -> string -> (string option, Diagnostic.t list) result
(** [format_source target source] parses [source] and pretty-prints the AST.
    [Error diags] means the source does not parse and must be left untouched.
    [Ok None] means the source parses but uses a construct the AST cannot
    represent faithfully, so the caller should fall back to a trivia-preserving
    line formatter. *)
