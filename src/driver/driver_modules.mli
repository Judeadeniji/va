val imports_of_source : Va_base.Target.t -> string -> string list
val resolve_import_path : from_file:string -> string -> string option
val stdlib_names : string list
val resolve_manifest_import : from_file:string -> string -> string option
val manifest_check : string -> (string list, string) result
val resolve_entry : allow_lib:bool -> string option
