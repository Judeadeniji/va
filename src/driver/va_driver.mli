(** Facade for the [va.driver] library. Only this library and [src/main.ml] may
    touch the filesystem or external tools. *)

module Discovery = Discovery
module Driver = Driver
module Driver_package = Driver_package
module Driver_manifest_schema = Driver_manifest_schema
module Driver_package_model = Driver_package_model
module Driver_modules = Driver_modules
module Driver_toml = Driver_toml
module Driver_unused = Driver_unused
module Driver_lint = Driver_lint
module Driver_lint_config = Driver_lint_config
module Driver_diag = Driver_diag

val run : unit -> unit
