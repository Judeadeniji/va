(** Shared source selection for [va fmt], [va check], and the other source
    commands (CLI unification, 2026-12-31).

    Selection (which paths the user named, or the package default), traversal
    (which files a directory contributes), and analysis (which files the
    compiler loads) are separate concepts. This module owns the first two;
    commands own analysis.

    Rules: no path selects the current package found by walking up to [va.toml];
    [.] inside a package is the same selection; an explicit directory that is a
    package root selects that package; any other explicit directory is
    traversed; explicit files are always selected, even hidden or ignored ones.
    Traversal skips hidden entries, [.git], build output, gitignored paths,
    symlinked directories, and nested package roots, and honors the package's
    [[files]] include/exclude patterns. Results are deduplicated by canonical
    identity and sorted, so output is deterministic. *)

type kind =
  | File
  | Folder
  | Package
      (** What the user actually passed: a [.va] file, a plain directory, or a
          package (no path, [.], or a directory holding [va.toml]). *)

type selection = {
  kinds : kind list;
      (** Selection kinds in the order first passed, deduplicated. *)
  files : string list;
      (** Selected [.va] files, display paths, sorted by canonical path. *)
  roots : string list;
      (** Analysis roots: the package entry for a package selection, otherwise
          the selected files. *)
  errors : string list;
      (** Exit-2 class problems with explicitly named paths (missing, not a VA
          source). Valid paths still select. *)
  skipped_symlinks : string list;
      (** Symlinked directories traversal refused to follow. *)
  batch : bool;
      (** True when the selection came from a package, a directory, or more than
          one path: batch summaries apply. *)
  package_root : string option;
}

val missing_message : string -> string
(** The one clean missing-path message every command prints. *)

val select : command:string -> paths:string list -> (selection, string) result
(** [select ~command ~paths] resolves [paths] (possibly empty) for [command]
    (used in error messages). [Error msg] is a fatal exit-2 problem: no package
    for the default selection, or an unreadable/invalid manifest. Per-path
    problems land in [selection.errors] instead, so valid paths still process.
*)

val package_entry : string -> string option
(** [package_entry dir] is the entry file of the package rooted at [dir], when
    [dir] holds a valid [va.toml] with an entry. *)

val glob_match : string -> string -> bool
(** [glob_match pattern path]: [*] and [?] stay within one path component, [**]
    crosses components. *)
