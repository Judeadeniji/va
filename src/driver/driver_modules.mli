val imports_of_source : Va_base.Target.t -> string -> string list

val imports_of_parsed : Va_base.Target.t -> Va_syntax.Ast.file -> string list
(** [imports_of_source] on an already-parsed file, so callers that parsed for
    another reason do not parse again. *)

type import_resolution =
  | Resolved of string
  | Not_found
  | Ambiguous of string * string

val resolve_import : from_file:string -> string -> import_resolution
(** Resolve an import literal relative to the importing file. Paths are
    normalized so the same file compares equal however it was spelled; both
    [x.va] and [x/index.va] existing is [Ambiguous]. *)

val resolve_import_path : from_file:string -> string -> string option

val import_error :
  ?target:Va_base.Target.t -> from_file:string -> string -> string option

val stdlib_names : string list
val expand_alias : from_file:string -> string -> (string, string) result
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
  ?target:Va_base.Target.t -> string -> (string list, string) result

val resolve_entry : allow_lib:bool -> string option

val package_name : unit -> string option
(** [name] from the [package] section of the nearest va.toml, if any. *)

val package_identity : string -> string
(** Canonical package root of a file, for pub(package) checks. *)

val import_escape_error : from_file:string -> string -> string option
val ambiguous_error : string -> string -> string -> string
val normalize_path : string -> string
val is_file : string -> bool

val stdlib_package_path_from :
  roots:string list -> from_file:string -> string -> string option

val import_candidates : from_file:string -> string -> string list
