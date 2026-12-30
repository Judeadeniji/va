(** The compiler-known panic family for completion, hover, and signature help.

    [panic], [assert], and [debug_assert] are not declared anywhere and need no
    import: the type checker gives them function types directly (see
    [typeck_name.ml]), and [unreachable] is an expression of its own. With no
    declaration to resolve to, hover and signature help used to return nothing
    for them. This catalogue carries their signatures and docs the same way the
    intrinsic catalogue does. A user declaration with one of these names shadows
    the builtin, and callers resolve declarations first, so this catalogue only
    answers when nothing else does.

    Like intrinsics, these have no source declaration, so go-to-definition
    returns null on purpose; hover is the documentation. *)

type t = {
  name : string;
  signature : string;
      (** Full spelling, for example [fn assert(cond: bool, msg: str): void]. *)
  params : string list;  (** Parameter labels for signature help. *)
  doc : string;  (** Plain explanation, one or two sentences. *)
  snippet : string;  (** Completion insert text, with tabstops. *)
}

val all : t list
(** Every compiler-known name, in catalogue order. *)

val find : string -> t option
(** Look up by name. *)

val at : Va_base.Target.t -> string -> int -> (t * int * int) option
(** The builtin whose use contains the byte offset, with its byte span. Matches
    a bare name expression or an [unreachable] expression, so a field, a named
    argument, or a declaration with the same spelling does not count. *)

val hover_markdown : t -> string
(** Signature and explanation as hover markdown. *)

val hover_json : string -> t -> int -> int -> Driver_lsp_json.json
(** LSP Hover value for a builtin at a byte span in a document. *)
