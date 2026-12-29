let words =
  String.concat " "
    (List.map (fun (c : Cli_help.command_info) -> c.name) Cli_help.commands)

let flags = String.concat " " (List.map (fun f -> "--" ^ f) Cli_help.all_flags)

let script = function
  | "bash" ->
      Some
        (Printf.sprintf
           {|# bash completion for va
_va() {
  local cur prev
  cur="${COMP_WORDS[COMP_CWORD]}"
  prev="${COMP_WORDS[COMP_CWORD-1]}"
  if [[ "$prev" == "va" || "$prev" == "help" ]]; then
    COMPREPLY=( $(compgen -W "%s" -- "$cur") )
  elif [[ "$cur" == --* ]]; then
    COMPREPLY=( $(compgen -W "%s" -- "$cur") )
  else
    COMPREPLY=( $(compgen -f -- "$cur") )
  fi
}
complete -F _va va
|}
           words flags)
  | "zsh" ->
      Some
        (Printf.sprintf
           {|#compdef va
_va() {
  local -a commands flags
  commands=(%s)
  flags=(%s)
  if (( CURRENT == 2 )); then
    _describe 'command' commands
  elif [[ "$words[CURRENT]" == --* ]]; then
    _describe 'option' flags
  else
    _files
  fi
}
_va "$@"
|}
           words flags)
  | "fish" ->
      let command_lines =
        String.concat "\n"
          (List.map
             (fun (c : Cli_help.command_info) ->
               Printf.sprintf
                 "complete -c va -n '__fish_use_subcommand' -a %s -d '%s'"
                 c.name c.summary)
             Cli_help.commands)
      in
      let flag_lines =
        String.concat "\n"
          (List.map
             (fun f -> Printf.sprintf "complete -c va -l %s" f)
             Cli_help.all_flags)
      in
      Some (command_lines ^ "\n" ^ flag_lines ^ "\n")
  | _ -> None
