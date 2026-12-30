(** Language server features for [va.toml].

    Automatic intellisense with no schema declaration: the schema is
    {!Driver_manifest_schema}, the same data the resolver checks against, and
    diagnostics reuse the resolver's own wording from
    {!Driver_package.parse_manifest_text}. *)

open Driver_lsp_json

val diagnostics : string -> json list
(** Publish-diagnostics payload for a manifest buffer. *)

val completion :
  uri:string -> ?trigger:string -> string -> int -> bool * json list
(** Completion items with the [isIncomplete] flag: path value lists are
    incomplete so typing and folder drilling re-query. Path fields (entry, bin,
    dependency [path], [alias] targets) complete files and folders relative to
    the manifest. *)

val hover : uri:string -> string -> int -> json
val document_symbols : string -> json list
val definition : uri:string -> string -> int -> json
val code_actions : uri:string -> string -> int * int -> json list
