val imports_of_source : Va_base.Target.t -> string -> string list

val imports_of_parsed : Va_base.Target.t -> Va_syntax.Ast.file -> string list
(** [imports_of_source] on an already-parsed file, so callers that parsed for
    another reason do not parse again. *)

val imports_with_spans_of_source :
  Va_base.Target.t -> string -> (string * Va_base.Span.t) list
(** Selected imports with the span of each quoted path string, quotes included.
    Import diagnostics blame that string, never the binding name it is assigned
    to. *)

val imports_with_spans_of_parsed :
  Va_base.Target.t -> Va_syntax.Ast.file -> (string * Va_base.Span.t) list
(** [imports_with_spans_of_source] on an already-parsed file. *)

type import_resolution =
  | Resolved of string
  | Not_found
  | Ambiguous of string * string

val resolve_import :
  ?alias_sanctioned:bool -> from_file:string -> string -> import_resolution
(** Resolve an import literal relative to the importing file. Paths are
    normalized so the same file compares equal however it was spelled; both
    [x.va] and [x/index.va] existing is [Ambiguous]. [alias_sanctioned] marks a
    literal produced by {!expand_alias}: the manifest declaring the alias may
    point across a package boundary, as a dependency path may, so the boundary
    check a written relative import must pass is skipped. *)

val resolve_import_path :
  ?alias_sanctioned:bool -> from_file:string -> string -> string option

val import_error :
  ?target:Va_base.Target.t ->
  ?alias_sanctioned:bool ->
  from_file:string ->
  string ->
  string option

val stdlib_names : string list

val expand_alias : from_file:string -> string -> (string * bool, string) result
(** Expand an [alias] name declared in the importing file's own va.toml to the
    literal it stands for, with the manifest-sanction flag described on
    {!resolve_import}. An alias to a standard library package, by name or by
    entry file path, expands to the package name, so both spellings are one
    module. A target that does not exist is an error naming the alias
    declaration. Only the importing file's own package manifest is consulted. *)

val alias_info : from_file:string -> string -> (string * string * string) option
(** Alias provenance for editor identification: when the literal's head is an
    [alias] declared in the importing file's own va.toml,
    [(alias name, target as written in the declaration, literal expansion
     resolves to)]. [None] when the literal is not an alias. *)

val manifest_import_names : from_file:string -> string list * string list
(** Dependency names and [alias] names declared in the importing file's own
    va.toml, for completion. *)

val import_name_target_dir : from_file:string -> string -> string option
(** Directory a declared import name points into, for completing a subpath after
    [name/]. *)

val stdlib_package_path : string -> string option
val stdlib_identity_of_path : string -> string option

val stdlib_entry_identity_of_path : string -> string option
(** The one clear diagnostic for an import that cannot resolve because it is
    ambiguous or escapes its package, if any. Resolution itself never prints. *)

val resolve_manifest_import :
  ?target:Va_base.Target.t -> from_file:string -> string -> string option

val import_warnings :
  ?target:Va_base.Target.t -> from_file:string -> string -> string list

val manifest_check :
  ?config:Cli.config ->
  ?target:Va_base.Target.t ->
  ?warning_sink:(string * int * int) list ref ->
  string ->
  (string list, string) result

val resolve_entry : allow_lib:bool -> string option

val package_name : unit -> string option
(** [name] from the [package] section of the nearest va.toml, if any. *)

val package_identity : string -> string
(** Canonical package root of a file, for field-visibility checks. *)

val import_escape_error :
  ?alias_sanctioned:bool -> from_file:string -> string -> string option

val ambiguous_error : string -> string -> string -> string
val normalize_path : string -> string
val is_file : string -> bool

val stdlib_package_path_from :
  roots:string list -> from_file:string -> string -> string option

val import_candidates : from_file:string -> string -> string list
