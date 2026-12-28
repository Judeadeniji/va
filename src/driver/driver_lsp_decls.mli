type decl = {
  dname : string;
  dspan : Va_base.Span.t;
  ddetail : string;
  duri : string;
}

val path_of_uri : string -> string
val uri_of_path : string -> string

val diagnostics_of :
  ?documents:(string * string) list ->
  ?uri:string ->
  Va_base.Target.t ->
  string ->
  Va_base.Diagnostic.t list

val all_declarations :
  ?documents:(string * string) list ->
  uri:string ->
  Va_base.Target.t ->
  string ->
  decl list
