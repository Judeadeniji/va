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
val add_dep : string -> string -> string -> (string, string) result
val remove_dep : string -> string -> (string, string) result
val update : string -> (string, string) result
