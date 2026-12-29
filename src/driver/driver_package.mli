type dep = {
  dname : string;
  dpath : string option;
  dversion_req : string option;
  dgit : string option;
  drev : string option;
  dbranch : string option;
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
val dep_pin_errors : dep -> string list
val valid_package_name : string -> bool
val version_satisfies : string -> string -> bool
val valid_version_req : string -> bool
val compare_versions : string -> string -> int
val read_file : string -> (string, string) result
val write_file : string -> string -> unit
val registry_dir : string -> string
val is_http_registry : string -> bool
val shell_quote : string -> string
val find_manifest_from : string -> string option
