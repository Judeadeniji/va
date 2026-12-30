(** Language server features for [va.toml].

    Automatic intellisense with no schema declaration: the schema is
    {!Driver_manifest_schema}, the same data the resolver checks against, and
    diagnostics reuse the resolver's own wording from
    {!Driver_package.parse_manifest_text}. *)

open Driver_lsp_json

val diagnostics : string -> json list
(** Publish-diagnostics payload for a manifest buffer. *)

val completion : uri:string -> string -> int -> json list
val hover : uri:string -> string -> int -> json
val document_symbols : string -> json list
val definition : uri:string -> string -> int -> json
val code_actions : uri:string -> string -> int * int -> json list
