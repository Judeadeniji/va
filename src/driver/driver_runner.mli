val run_cases :
  validate_sanitize:(Cli.config -> unit) ->
  target_of_config:(Cli.config -> Va_base.Target.t) ->
  entry_path:(Cli.config -> command:string -> allow_lib:bool -> string) ->
  read_source:(string -> (string, string) result) ->
  fail:(Cli.config -> string -> unit) ->
  compile_source:
    (config:Cli.config ->
    file:string ->
    target:Va_base.Target.t ->
    string ->
    (string * string list, string) result) ->
  default_output:(target:Va_base.Target.t -> file:string -> string) ->
  run_program:(string -> int) ->
  Cli.config ->
  bench:bool ->
  unit
