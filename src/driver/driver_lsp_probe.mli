(** HIR probe for receiver types syntax cannot name. *)

val probe_receiver_ty :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  receiver_start:int ->
  receiver_end:int ->
  partial_end:int ->
  Va_hir.Hir.ty option
(** The type of the receiver expression spanning [receiver_start] to
    [receiver_end], where the text from [receiver_end] to [partial_end] is the
    dot and partial member name. The file is re-analyzed through the diagnostics
    cache with the member access removed or the statement completed; [None] when
    no probe typechecks or the receiver has no honest type. *)
