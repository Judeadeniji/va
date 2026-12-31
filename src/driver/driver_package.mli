type dep = {
  dname : string;
  dpath : string option;
  dversion_req : string option;
  dgit : string option;
  drev : string option;
  dbranch : string option;
  durl : string option;
  dsha256 : string option;
  dtarget : string option;
}

type manifest = {
  mname : string option;
  mversion : string option;
  medition : string option;
  mdeps : dep list;
  mall_deps : dep list;
  mnative_libs : string list;
  mdefault_target : string option;
  (* [targets] default = "<arch>-<os>-<abi>" full triple *)
  msupported_targets : string list;
      (* [targets] supported = [...]; checked by the matrix (M3) *)
  mcheck_targets : string option;
      (* [targets] check = "all" | "host" | "none" *)
  mentry : string option;
  mbin : string option;
  mlegacy_package_entry : string option;
  maliases : (string * string) list;
  (* [alias] import shorthand: name -> long import target. An alias
     is only a shorter spelling; the target keeps its identity. *)
  mlint : (string * Va_base.Lint_family.level) list;
  mfiles_include : string list;
  mfiles_exclude : string list;
  (* [lint] section entries in written order: family name (or the
     [lint] group) to level. Order matters, see Driver_lint_config. *)
  mwarnings : string list;
}

val parse_manifest_text :
  ?target:Va_base.Target.t -> string -> manifest * string list

val parse_manifest :
  ?target:Va_base.Target.t -> string -> (manifest * string list, string) result

val dep_pin_errors : dep -> string list
(** [mdeps] are the dependencies for [target] (host by default); [mall_deps]
    covers every target, for the lockfile. *)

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
