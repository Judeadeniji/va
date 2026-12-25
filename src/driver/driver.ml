let run () =
  match Cli.eval () with
  | Cli.Config config -> print_endline (Cli.show config)
  | Cli.Help | Cli.Version -> exit Cmdliner.Cmd.Exit.ok
  | Cli.Invalid_cli -> exit Cmdliner.Cmd.Exit.cli_error
