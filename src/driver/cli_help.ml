type command_info = {
  name : string;
  summary : string;
  usage : string;
  examples : string list;
  flags : string list;
  min_args : int;
  max_args : int;
  arg_name : string;
}

let global_flags = [ "color"; "message-format"; "verbose"; "quiet" ]

let compile_flags =
  [
    "target";
    "mode";
    "release-safe";
    "release-fast";
    "release-small";
    "freestanding";
    "sanitize";
    "debug-info";
    "lib";
    "warn";
    "error-limit";
  ]

let info name summary usage examples flags min_args max_args arg_name =
  {
    name;
    summary;
    usage;
    examples;
    flags = global_flags @ flags;
    min_args;
    max_args;
    arg_name;
  }

let commands =
  [
    info "build" "Compile a program to an executable"
      "va build [ENTRY] [options]"
      [ "va build"; "va build main.va -o app"; "va build --release-fast" ]
      (compile_flags @ [ "output" ])
      0 1 "ENTRY";
    info "run" "Compile and run a program"
      "va run [ENTRY] [options] [-- ARGS...]"
      [ "va run"; "va run main.va -- --port 8080" ]
      (compile_flags @ [ "output" ])
      0 1 "ENTRY";
    info "check" "Type-check without building" "va check [ENTRY] [options]"
      [ "va check"; "va check main.va -Werror" ]
      compile_flags 0 1 "ENTRY";
    info "test" "Run test blocks" "va test [ENTRY] [options]"
      [ "va test"; "va test --filter parser" ]
      (compile_flags @ [ "filter" ])
      0 1 "ENTRY";
    info "bench" "Run bench blocks" "va bench [ENTRY] [options]"
      [ "va bench"; "va bench --filter sort" ]
      (compile_flags @ [ "filter" ])
      0 1 "ENTRY";
    info "fmt" "Format VA source" "va fmt <FILE|DIR|-> [--check]"
      [ "va fmt main.va"; "va fmt src --check"; "va fmt - < main.va" ]
      [ "check" ] 1 1 "FILE";
    info "fix" "Format, then report lint warnings" "va fix <FILE> [--dry-run]"
      [ "va fix main.va"; "va fix main.va --dry-run" ]
      [ "check"; "dry-run" ] 1 1 "FILE";
    info "lint" "Report lint warnings" "va lint <FILE> [--check]"
      [ "va lint main.va" ] [ "check" ] 1 1 "FILE";
    info "doc" "Generate API documentation"
      "va doc <FILE> [--message-format=json]"
      [ "va doc main.va"; "va doc --message-format=json main.va" ]
      [] 1 1 "FILE";
    info "new" "Create a new package" "va new <NAME>"
      [ "va new myapp"; "cd myapp && va run" ]
      [] 1 1 "NAME";
    info "init" "Initialize a package in this directory" "va init [NAME]"
      [ "va init"; "va init myapp" ]
      [] 0 1 "NAME";
    info "dump" "Print the intermediate representation" "va dump [ENTRY] [--ir]"
      [ "va dump main.va"; "va dump --ir main.va" ]
      (compile_flags @ [ "ir" ]) 0 1 "ENTRY";
    info "lex" "Print the token stream" "va lex <FILE>" [ "va lex main.va" ]
      [ "target" ] 1 1 "FILE";
    info "explain" "Explain a diagnostic code" "va explain <CODE>"
      [ "va explain E0307" ] [] 1 1 "CODE";
    info "lsp" "Run the language server over stdio" "va lsp" [ "va lsp" ]
      [ "target" ] 0 0 "";
    info "add" "Add a path dependency" "va add <NAME> <PATH>"
      [ "va add mylib ../mylib" ]
      [] 2 2 "NAME PATH";
    info "remove" "Remove a dependency" "va remove <NAME>" [ "va remove mylib" ]
      [] 1 1 "NAME";
    info "update" "Resolve and lock dependencies" "va update [--registry DIR]"
      [ "va update" ] [ "registry" ] 0 0 "";
    info "publish" "Publish this package to a registry"
      "va publish [--dry-run] [--registry DIR]"
      [ "va publish --dry-run"; "va publish --registry ./registry" ]
      [ "dry-run"; "registry" ] 0 0 "";
    info "completions" "Print shell completions"
      "va completions <bash|zsh|fish>"
      [ "va completions bash > ~/.local/share/bash-completion/completions/va" ]
      [] 1 1 "SHELL";
    info "help" "Show help" "va help [COMMAND]"
      [ "va help"; "va help build" ]
      [] 0 1 "COMMAND";
    info "version" "Show the version" "va version" [ "va version"; "va -V" ] []
      0 0 "";
  ]

let find name = List.find_opt (fun c -> c.name = name) commands

let flag_docs =
  [
    ("color", "--color <auto|always|never>  Color output (default: auto)");
    ("message-format", "--message-format <human|json>  Diagnostic/output format");
    ("json", "--json  Shorthand for --message-format=json");
    ("verbose", "-v, --verbose  Show progress and timing");
    ("quiet", "-q, --quiet  Suppress informational output and warnings");
    ("target", "-t, --target <ARCH-OS>  Target, for example x86_64-linux");
    ( "mode",
      "--mode <debug|release-safe|release-fast|release-small>  Build mode" );
    ("release-safe", "--release-safe  Checked release build");
    ("release-fast", "--release-fast  Fast release build");
    ("release-small", "--release-small  Small release build");
    ("freestanding", "--freestanding  Build without a hosted runtime");
    ( "sanitize",
      "--sanitize <address,leak,thread,undefined>  Enable sanitizer checks" );
    ("debug-info", "-g, --debug-info  Emit debug info");
    ("lib", "-l <LIB>  Link against a library (repeatable)");
    ("warn", "-W<WARN>  Warning policy, for example -Werror or -Wno-unused");
    ("error-limit", "--error-limit <N>  Stop after N errors (0 = all)");
    ("output", "-o, --output <FILE>  Output executable path");
    ("filter", "--filter <TEXT>  Only run tests/benches matching TEXT");
    ("check", "--check  Verify only; exit 1 if anything would change");
    ("dry-run", "--dry-run  Show what would happen; write nothing");
    ("registry", "--registry <DIR>  Registry directory");
    ("ir", "--ir  Dump the intermediate representation");
    ("help", "-h, --help  Show help");
    ("version", "-V, --version  Show the version");
  ]

let flag_doc name = List.assoc_opt name flag_docs
let all_flags = List.map fst flag_docs

let edit_distance a b =
  let la = String.length a and lb = String.length b in
  let prev = Array.init (lb + 1) (fun j -> j) in
  for i = 1 to la do
    let cur = Array.make (lb + 1) i in
    for j = 1 to lb do
      let cost = if a.[i - 1] = b.[j - 1] then 0 else 1 in
      cur.(j) <- min (min (prev.(j) + 1) (cur.(j - 1) + 1)) (prev.(j - 1) + cost)
    done;
    Array.blit cur 0 prev 0 (lb + 1)
  done;
  prev.(lb)

let suggest word candidates =
  let scored =
    List.map (fun c -> (edit_distance word c, c)) candidates
    |> List.sort (fun (a, _) (b, _) -> compare a b)
  in
  match scored with
  | (distance, candidate) :: _
    when distance <= 2 || String.starts_with ~prefix:word candidate ->
      Some candidate
  | _ -> None

let heading color text = Driver_style.bold color text
let cmd_name color text = Driver_style.accent color text

let render_main ~color =
  let lines =
    [
      heading color "va" ^ " — the VA compiler";
      "";
      heading color "Usage:";
      "  va <command> [arguments] [options]";
      "  va [ENTRY]            build the package entry (or ENTRY)";
      "";
      heading color "Commands:";
    ]
    @ List.map
        (fun c -> Printf.sprintf "  %-14s %s" (cmd_name color c.name) c.summary)
        commands
    @ [
        "";
        heading color "Examples:";
        "  va new myapp && cd myapp && va run";
        "  va build --release-fast -o app";
        "  va check -Werror";
        "  va explain E0307";
        "";
        "Run "
        ^ cmd_name color "va help <command>"
        ^ " for command options. " ^ cmd_name color "va -V"
        ^ " shows the version.";
        "";
        heading color "Exit codes:";
        "  0 success · 1 compile/test failure · 2 usage error · 101 panic";
        "  `va run` exits with the program's own exit code.";
      ]
  in
  String.concat "\n" lines ^ "\n"

let render_command ~color (c : command_info) =
  let flag_lines =
    List.filter_map
      (fun name -> Option.map (fun doc -> "  " ^ doc) (flag_doc name))
      (c.flags @ [ "help" ])
  in
  let lines =
    [
      heading color ("va " ^ c.name) ^ " — " ^ c.summary;
      "";
      heading color "Usage:";
      "  " ^ c.usage;
      "";
      heading color "Examples:";
    ]
    @ List.map (fun e -> "  " ^ e) c.examples
    @ [ ""; heading color "Options:" ]
    @ flag_lines
    @ [
        "";
        "Global options may appear before or after the command, for example";
        "  va --color=always " ^ c.name;
      ]
  in
  String.concat "\n" lines ^ "\n"
