(** Which language a document belongs to, for request routing.

    The server serves two document kinds: VA source and the [va.toml] manifest.
    Everything else is foreign and gets no VA or manifest features, even if a
    client sends it: a [Cargo.toml] or [pyproject.toml] buffer must never
    receive VA diagnostics, completions, or symbols, and a [va.toml] buffer must
    never receive VA language suggestions. The client selector already scopes to
    [va.toml]; this is the server-side guard behind it. *)

type kind =
  | Manifest  (** A file named exactly [va.toml]. *)
  | Va  (** VA source. *)
  | Foreign  (** Anything else: no features from this server. *)

val kind_of_uri : string -> kind
(** Classify by file name alone: [va.toml] is the manifest, any other [.toml]
    file is foreign, and everything else is VA source (an extensionless or
    untitled buffer a client chose to send). *)

val classify : language_id:string option -> string -> kind
(** Classify with the [languageId] from [textDocument/didOpen] when known. The
    file name wins for TOML: [va.toml] is the manifest and any other [.toml]
    file is foreign whatever the client claims. A non-VA [languageId] on any
    other name is foreign; [va] and an absent [languageId] fall back to
    {!kind_of_uri}. *)

val empty_diagnostics : string -> Driver_lsp_json.json
(** A publishDiagnostics notification with no diagnostics, to clear stale ones
    from a document this server does not claim. *)
