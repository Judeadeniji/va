type dep = {
  dname : string;
  dpath : string option;
  dversion_req : string option;
  dgit : string option;
  drev : string option;
  durl : string option;
  dsha256 : string option;
}

type manifest = {
  mname : string option;
  mversion : string option;
  medition : string option;
  mdeps : dep list;
  mnative_libs : string list;
}

val parse_manifest : string -> (manifest * string list, string) result
val validate : string -> manifest -> string list -> string list
val verify_lockfile : string -> (unit, string) result
val valid_package_name : string -> bool
val version_satisfies : string -> string -> bool
val hash_tree : string -> string
val find_manifest_from : string -> string option
val registry_dir : string -> string
val resolve_registry_dep : string -> dep -> string option
val read_file : string -> (string, string) result
val write_file : string -> string -> unit
val write_lockfile : string -> (manifest, string) result
val is_http_registry : string -> bool
val shell_quote : string -> string
