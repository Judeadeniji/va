(** Workspace file discovery for language server searches that must cover files
    the editor does not have open, such as references and rename.

    Candidates come from the workspace roots reported at initialize, the package
    containing the defining or cursor file (the nearest [va.toml] at or above
    it, plus that manifest's path dependencies), and, when neither exists, the
    directories holding those files. The walk skips version control and build
    directories, hidden directories, and paths matched by simple [.gitignore]
    patterns. Open buffers always win over the text on disk. *)

val candidate_files :
  roots:string list ->
  documents:(string * string) list ->
  defining_path:string ->
  cursor_path:string ->
  (string * string) list
(** Candidate [(uri, text)] pairs for [.va] files, sorted by path and
    deduplicated by real path. The defining and cursor files are always present
    when they can be read or are open. The walk is capped so a huge tree cannot
    wedge the server; see the implementation for the exact limits. *)
