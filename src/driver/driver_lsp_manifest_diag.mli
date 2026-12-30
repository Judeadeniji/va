(** Publish-diagnostics payload for a [va.toml] buffer, in the resolver's own
    wording. *)

val diagnostics : string -> Driver_lsp_json.json list
