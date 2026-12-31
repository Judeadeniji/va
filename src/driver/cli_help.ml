type command_info = {
  group : string;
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
    "cpu";
    "mode";
    "release-safe";
    "release-fast";
    "release-small";
    "freestanding";
    "static";
    "sanitize";
    "debug-info";
    "lib";
    "warn";
    "error-limit";
    "check-deps";
  ]

let info group name summary usage examples flags min_args max_args arg_name =
  {
    group;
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
    info "Compile" "build" "Compile a program to an executable"
      "va build [ENTRY] [options]"
      [ "va build"; "va build main.va -o app"; "va build --release-fast" ]
      (compile_flags @ [ "output" ])
      0 1 "ENTRY";
    info "Compile" "run" "Compile and run a program"
      "va run [ENTRY] [options] [-- ARGS...]"
      [ "va run"; "va run main.va -- --port 8080" ]
      (compile_flags @ [ "output" ])
      0 1 "ENTRY";
    info "Compile" "check" "Type-check declared targets, no building"
      "va check [PATH...] [--lint] [--fix] [options]"
      [
        "va check";
        "va check main.va -Werror";
        "va check --lint src";
        "va check --fix";
        "va check - --stdin-path main.va";
      ]
      (compile_flags @ [ "lint"; "fix"; "dry-run"; "stdin-path"; "json" ])
      0 9999 "PATH";
    info "Compile" "test" "Run test blocks" "va test [ENTRY] [options]"
      [ "va test"; "va test --filter parser" ]
      (compile_flags @ [ "filter" ])
      0 1 "ENTRY";
    info "Compile" "bench" "Run bench blocks" "va bench [ENTRY] [options]"
      [ "va bench"; "va bench --filter sort" ]
      (compile_flags @ [ "filter" ])
      0 1 "ENTRY";
    info "Source tools" "fmt" "Format VA source"
      "va fmt [PATH...] [--check] [options]"
      [ "va fmt"; "va fmt main.va"; "va fmt src --check"; "va fmt - < main.va" ]
      [ "check"; "error-limit"; "json" ]
      0 9999 "PATH";
    info "Source tools" "doc" "Generate API documentation"
      "va doc [PATH...] [--message-format=json]"
      [ "va doc"; "va doc main.va"; "va doc --message-format=json main.va" ]
      [ "error-limit"; "json" ] 0 9999 "PATH";
    info "Project" "new" "Create a new package" "va new <NAME>"
      [ "va new myapp"; "cd myapp && va run" ]
      [] 1 1 "NAME";
    info "Project" "init" "Initialize a package in this directory"
      "va init [NAME]"
      [ "va init"; "va init myapp" ]
      [] 0 1 "NAME";
    info "Source tools" "dump" "Print the intermediate representation"
      "va dump [ENTRY] [--mir | --llvm | --asm | --builtin] [-o FILE]"
      [
        "va dump main.va";
        "va dump --mir main.va";
        "va dump --llvm -o main.ll main.va";
        "va dump --llvm main.va";
        "va dump --asm main.va";
        "va dump --builtin";
        "va dump --builtin --target x86_64-linux-gnu --mode release-fast";
      ]
      (compile_flags @ [ "mir"; "llvm"; "llvm-ir"; "asm"; "builtin"; "output" ])
      0 1 "ENTRY";
    info "Source tools" "lex" "Print the token stream" "va lex [PATH...]"
      [ "va lex main.va"; "va lex src" ]
      [ "target"; "error-limit"; "json" ]
      0 9999 "PATH";
    info "Source tools" "explain" "Explain a diagnostic code"
      "va explain <CODE>" [ "va explain E0307" ] [] 1 1 "CODE";
    info "Source tools" "lsp" "Run the language server over stdio" "va lsp"
      [ "va lsp" ] [ "target" ] 0 0 "";
    info "Packages" "add" "Add a path dependency" "va add <NAME> <PATH>"
      [ "va add mylib ../mylib" ]
      [] 2 2 "NAME PATH";
    info "Packages" "remove" "Remove a dependency" "va remove <NAME>"
      [ "va remove mylib" ] [] 1 1 "NAME";
    info "Packages" "update" "Resolve and lock dependencies"
      "va update [--registry DIR]" [ "va update" ] [ "registry" ] 0 0 "";
    info "Packages" "publish" "Publish this package to a registry"
      "va publish [--dry-run] [--registry DIR]"
      [ "va publish --dry-run"; "va publish --registry ./registry" ]
      [ "dry-run"; "registry" ] 0 0 "";
    info "Packages" "package" "Show resolved package entry points"
      "va package [PATH] [--json]"
      [ "va package"; "va package --json" ]
      [ "json" ] 0 1 "PATH";
    info "Meta" "completions" "Print shell completions"
      "va completions <bash|zsh|fish>"
      [ "va completions bash > ~/.local/share/bash-completion/completions/va" ]
      [] 1 1 "SHELL";
    info "Meta" "env" "Show compiler environment paths and target facts"
      "va env [--target <ARCH-OS[-ABI]>] [--mode <MODE>]"
      [ "va env"; "va env --target wasm32-wasi" ]
      [
        "target";
        "cpu";
        "mode";
        "release-safe";
        "release-fast";
        "release-small";
        "static";
      ]
      0 0 "";
    info "Meta" "targets" "List supported targets with ABI and optimize"
      "va targets [--mode <MODE>]"
      [ "va targets"; "va targets --mode release-fast" ]
      [ "mode"; "release-safe"; "release-fast"; "release-small" ]
      0 0 "";
    info "Meta" "help" "Show help" "va help [COMMAND]"
      [ "va help"; "va help build" ]
      [] 0 1 "COMMAND";
    info "Meta" "version" "Show the version" "va version"
      [ "va version"; "va -V" ] [] 0 0 "";
  ]

let find name = List.find_opt (fun c -> c.name = name) commands

let flag_docs =
  [
    ( "color",
      "--color <auto|on|off|always|never>  Color output (default: auto; on = \
       always, off = never)" );
    ( "message-format",
      "--message-format <human|json>  Diagnostic/output format (default: human)"
    );
    ("json", "--json  Shorthand for --message-format=json");
    ("verbose", "-v, --verbose  Show progress and timing");
    ("quiet", "-q, --quiet  Suppress informational output and warnings");
    ( "target",
      "-t, --target <ARCH-OS[-ABI]>  Target, for example x86_64-linux, \
       x86_64-linux-gnu, or wasm32-wasi (default: [targets] default in \
       va.toml, else host with abi none; see `va targets`)" );
    ( "cpu",
      "--cpu <CPU>  CPU to generate code for, for example generic,        \
       x86-64-v3, or native (default: portable baseline for the target;        \
       native and x86-64-v3 are opt-ins, the binary then needs that CPU)" );
    ( "mode",
      "--mode <debug|release-safe|release-fast|release-small>  Build mode \
       (default: debug)" );
    ( "release-safe",
      "--release-safe  Optimized, all safety checks kept (overflow, bounds)" );
    ( "release-fast",
      "--release-fast  Optimized for speed; same arithmetic and safety checks \
       as every mode, debug_assert stripped" );
    ("release-small", "--release-small  Optimized for size, safety checks kept");
    ("freestanding", "--freestanding  Build without a hosted runtime");
    ( "static",
      "--static  Link libc statically (gnu/musl targets; plain error where no \
       static libc is available)" );
    ( "sanitize",
      "--sanitize <address,leak,thread,undefined>  Enable sanitizer checks" );
    ("debug-info", "-g, --debug-info  Emit debug info");
    ("lib", "-l <LIB>  Link against a library (repeatable)");
    ( "warn",
      "-W<WARN>  Lint level for one family, overriding va.toml: \
       -Wnaming        warns, -Wno-unused allows, -Wdeny-shadow and \
       -Wforbid-shadow error,        -Werror promotes every warning" );
    ( "lint",
      "--lint  Also report syntax, correctness, and guideline lint findings at \
       the [lint] levels in va.toml (va check)" );
    ( "fix",
      "--fix  Apply verified machine fixes in place, then report what remains; \
       implies --lint (va check)" );
    ( "stdin-path",
      "--stdin-path <PATH>  File identity for source read from stdin with `va \
       check -`: package context, imports, and diagnostic names" );
    ( "error-limit",
      "--error-limit <N>  Stop after N errors (default: 20; 0 = all)" );
    ( "output",
      "-o, --output <FILE>  Output path (build/run default: entry file stem, \
       plus .exe on Windows or .wasm for wasm; dump default: stdout)" );
    ( "check-deps",
      "--check-deps  Check every declaration in dependencies too, not only \\\n\
      \       the ones this program reaches" );
    ("filter", "--filter <TEXT>  Only run tests/benches matching TEXT");
    ( "check",
      "--check  Verify formatting only; exit 1 if anything would change (va \
       fmt)" );
    ("dry-run", "--dry-run  Show what would happen; write nothing");
    ("registry", "--registry <DIR>  Registry directory");
    ("mir", "--mir  Dump MIR (the default; -o writes a file)");
    ( "llvm",
      "--llvm, --llvm-ir  Dump LLVM IR (default: stdout; -o writes a file)" );
    ("llvm-ir", "--llvm-ir  Alias for --llvm");
    ("asm", "--asm  Dump assembly (default: stdout; -o writes a file)");
    ( "builtin",
      "--builtin  Dump the builtin target facts for the selected target and \
       mode; no entry file is needed" );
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
let group_order = [ "Project"; "Compile"; "Source tools"; "Packages"; "Meta" ]

let exit_codes (c : command_info) =
  match c.name with
  | "run" ->
      "0 program success · program's own code on exit · 1 compile failure · 2 \
       usage error · 101 panic"
  | "test" | "bench" ->
      "0 all passed · 1 failures or compile failure · 2 usage error"
  | "fmt" ->
      "0 clean · 1 parse error or would-change with --check · 2 missing path, \
       no package, or usage error"
  | "check" ->
      "0 clean or warnings only · 1 errors, enforced findings, or warnings \
       with -Werror · 2 missing path, no package, or usage error · 101 panic"
  | _ -> "0 success · 1 compile failure · 2 usage error · 101 panic"

let file_types (c : command_info) =
  match c.name with
  | "build" | "run" | "test" | "bench" | "dump" ->
      Some
        "ENTRY is a .va source file or a package directory; omitted, the \
         package entry is used\n\
        \  (va.toml `entry`/`bin`, else main.va beside va.toml; \
         test/bench/dump also accept lib.va beside va.toml)"
  | "check" ->
      Some
        "PATH is a .va file or directory, repeated freely; omitted or `.` \
         selects the current package.\n\
        \  Selected files are analysis roots: imports resolve and the \
         dependency graph is checked with them.\n\
        \  Plain check reports mandatory errors and enforced lint families; \
         --lint adds every configured family;\n\
        \  --fix applies verified machine fixes and implies --lint. `-` reads \
         stdin and needs --stdin-path."
  | "fmt" ->
      Some
        "PATH is a .va file or directory, repeated freely; omitted or `.` \
         selects the current package.\n\
        \  Traversal skips hidden entries, build output, gitignored files, and \
         nested packages;\n\
        \  naming a file explicitly always formats it. `-` reads stdin and \
         writes stdout."
  | "doc" | "lex" ->
      Some
        "PATH is a .va file or directory, repeated freely; omitted selects the \
         current package"
  | _ -> None

let flag_group = function
  | "color" | "message-format" | "json" | "verbose" | "quiet" | "help"
  | "version" ->
      "General"
  | "lib" | "output" | "static" -> "Link"
  | "filter" -> "Test"
  | "mir" | "llvm" | "llvm-ir" | "asm" | "builtin" -> "Dump"
  | "registry" -> "Package"
  | "dry-run" | "check" | "lint" | "fix" | "stdin-path" -> "Source tools"
  | _ -> "Compile"

let render_main ~color =
  let grouped =
    List.concat_map
      (fun group ->
        [ ""; heading color (group ^ ":") ]
        @ List.filter_map
            (fun c ->
              if c.group = group then
                Some
                  (Printf.sprintf "  %-14s %s" (cmd_name color c.name) c.summary)
              else None)
            commands)
      group_order
  in
  let lines =
    [
      heading color "va" ^ " — the VA compiler";
      "";
      heading color "Usage:";
      "  va <command> [arguments] [options]";
      "  va [ENTRY]            build the package entry (or ENTRY)";
    ]
    @ grouped
    @ [
        "";
        heading color "Examples:";
        "  va new myapp && cd myapp && va run";
        "  va build --release-fast -o app";
        "  va check -Werror";
        "  va explain E0307";
        "";
        heading color "Build modes:";
        "  debug (default)   no optimization, all safety checks";
        "  release-safe      optimized, all safety checks kept";
        "  release-fast      optimized for speed, same checks, debug_assert off";
        "  release-small     optimized for size, safety checks kept";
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
  let groups =
    [ "General"; "Compile"; "Source tools"; "Link"; "Dump"; "Test"; "Package" ]
  in
  let option_lines =
    List.concat_map
      (fun group ->
        let docs =
          List.filter_map
            (fun name ->
              if flag_group name = group then
                Option.map (fun doc -> "  " ^ doc) (flag_doc name)
              else None)
            (c.flags @ [ "help" ])
        in
        if docs = [] then [] else (heading color (group ^ ":") :: docs) @ [ "" ])
      groups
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
    @ (match file_types c with
      | Some text -> [ ""; heading color "Files:"; "  " ^ text ]
      | None -> [])
    @ [ ""; heading color "Options:" ]
    @ option_lines
    @ [
        heading color "Exit codes:";
        "  " ^ exit_codes c;
        "";
        "Global options may appear before or after the command, for example";
        "  va --color=always " ^ c.name;
      ]
  in
  String.concat "\n" lines ^ "\n"
