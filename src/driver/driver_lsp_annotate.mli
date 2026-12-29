(** Type annotation sites for code actions. *)

type site = {
  aname : string;
  aname_span : Va_base.Span.t;
      (** The binding pattern, function name, or closure body span. *)
  ainsert : int;  (** Byte offset where [: T] would be inserted. *)
  aty : string;  (** The resolved type, in source form. *)
  awritten : (int * int) option;
      (** Byte span of a written [: T], colon included, when present. *)
  akind : [ `Binding | `Return ];
}

val sites :
  cache:Driver_lsp_diag.cache ->
  roots:string list ->
  documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  site list
(** Every binding and function or closure return whose resolved type is known,
    annotated or not. Import bindings are excluded, and a destructuring pattern
    is one site for the whole pattern. *)
