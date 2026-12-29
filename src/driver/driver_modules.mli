val imports_of_source : Va_base.Target.t -> string -> string list

type import_resolution =
  | Resolved of string
  | Not_found
  | Ambiguous of string * string

val resolve_import : from_file:string -> string -> import_resolution
(** Resolve an import literal relative to the importing file. Paths are
    normalized so the same file compares equal however it was spelled; both
    [x.va] and [x/index.va] existing is [Ambiguous]. *)

val resolve_import_path : from_file:string -> string -> string option
val stdlib_names : string list
val resolve_manifest_import : from_file:string -> string -> string option
val manifest_check : string -> (string list, string) result
val resolve_entry : allow_lib:bool -> string option
