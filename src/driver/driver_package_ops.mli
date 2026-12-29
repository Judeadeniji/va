val add_dep : string -> string -> string -> (string, string) result
val remove_dep : string -> string -> (string, string) result
val update : string -> (string, string) result
val validate : string -> Driver_package.manifest -> string list -> string list
val resolve_registry_dep : string -> Driver_package.dep -> string option
val write_lockfile : string -> (Driver_package.manifest, string) result
val sha256_hex : string -> string
val hash_tree : string -> string
val lockfile_text : string -> Driver_package.manifest -> string
