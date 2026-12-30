(** Canonical package model: the one resolver every consumer uses.
    Compatibility: current minor 0.1.0, staged warnings become errors in 0.2.0
    (pinned at Gate 2 authorization, 2026-12-30). *)

val current_minor : string
val boundary_minor : string

type source =
  | Path_source of string (* canonical root *)
  | Registry_source of string * string * string * string
  | Git_source of string * string * string
  | Tarball_source of string * string
  | Stdlib_source of string

val source_identity : source -> string

type instance = { iid : int; isource : source }

val dedupe_instances : source list -> instance list
(** Same source identity is one instance; order preserved. *)

type kind = Library | Program | Both

type package = {
  proot : string;
  pmanifest_path : string;
  pmanifest : Driver_package.manifest;
  pentry : string option;
  pbin : string option;
  pkind : kind;
  pidentity : string;
  pdiagnostics : string list;
}

val canonical : string -> string
val normalize_path : string -> string
val within : root:string -> string -> bool
val nearest_manifest : string -> string option

val resolve_root :
  ?target:Va_base.Target.t -> string -> (package, string) result

val resolve_for_file :
  ?target:Va_base.Target.t -> string -> (package option, string) result

val legacy_entry : package -> string option
(** Legacy probing face (src/lib.va, src/main.va, index.va) retained during the
    compatibility stage for dependency entry staging. *)

type lock_edge = { lalias : string; lsource : string }

val normalize_relative : string -> string
val lock_edge_text : lock_edge -> string
val parse_lock_edge : string -> lock_edge option

val fix_manifest_text : string -> string
(** Move [package] entry to the root table. Idempotent. *)
