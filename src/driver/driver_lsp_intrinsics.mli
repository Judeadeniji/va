(** The closed intrinsic set for completion, hover, and signature help.

    The compiler source of truth is [check_intrinsic] in
    src/hir/typeck/typeck_ops.ml. Every name it accepts is catalogued here;
    names it rejects, such as [@atomic_lock_free] and [@frame_alloc], are absent
    so completion never offers an intrinsic that then fails to compile. Update
    this catalogue in the same change that updates [check_intrinsic].

    Intrinsics have no source declaration, so go-to-definition on one returns
    null on purpose; hover carries the signature instead. *)

type t = {
  name : string;  (** Without the [@]. *)
  signature : string;  (** Full spelling, for example [@size_of(T): usize]. *)
  params : string list;  (** Parameter labels for signature help. *)
  doc : string;  (** Plain explanation, one or two sentences. *)
  unsafe : bool;  (** True when an [unsafe] block is required. *)
  snippet : string;  (** Completion insert text after the [@], with tabstops. *)
}

val all : t list
(** Every intrinsic, in catalogue order. *)

val find : string -> t option
(** Look up by name without the [@]. *)

val at : string -> int -> (t * int * int) option
(** The intrinsic whose name contains the byte offset, with the byte span
    covering the [@] and the name. [None] when the word at the offset is not an
    intrinsic name. *)

val hover_markdown : t -> string
(** Signature, explanation, and the unsafe requirement when there is one, as
    hover markdown. *)

val hover_json : string -> t -> int -> int -> Driver_lsp_json.json
(** LSP Hover value for an intrinsic at a byte span in a document. *)

val argument_hints : Va_base.Target.t -> string -> (int * int * string) list
(** (argument start and end byte offsets, [name:] label) for intrinsic call
    arguments, from the catalogue parameter names. An argument that already
    spells the parameter name gets no hint, and [@import] gets none at all: its
    string literal path needs no label. *)
