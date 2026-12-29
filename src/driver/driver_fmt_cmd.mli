val fmt :
  target_of_config:(Cli.config -> Va_base.Target.t) ->
  read_source:(string -> (string, string) result) ->
  fail:(string -> 'a) ->
  Cli.config ->
  unit
