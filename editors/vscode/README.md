# VA (V∆) for VS Code

Language support for VA, a systems language with explicit memory, lexical
frame regions, and nothing hidden. This extension is the reference VS Code
client for the `va lsp` language server that ships with the VA toolchain.

## Features

- Syntax highlighting (TextMate grammar) for `.va` files: keywords, builtin
  types, doc comments (`///` and `/** ... */`), nested block comments,
  attributes (`#[inline]`), intrinsics (`@import`, `@size_of`), raw strings
  (`r"..."`), fenced strings (triple backticks), char literals, and the full
  operator set, including error union `T | E`, optional `?T`, slice `[]T`,
  pointer `*T` and `[*]T`, wrapping `+%` and saturating `+|` arithmetic.
- Language server features, provided by `va lsp` over stdio: diagnostics,
  formatting (the canonical `va fmt` rules), hover, go to definition, go to
  type definition, find references, rename with prepare rename, completion
  (triggered by `.`), signature help (triggered by `(` and `,`),
  document symbols, workspace symbols, document highlight, folding ranges,
  selection ranges, semantic tokens, and code actions.
- Snippets for functions, structs, enums, error enums, control flow, `test`
  and `bench` blocks, `defer` and `errdefer`, imports, unsafe blocks,
  comptime constants, type functions, extern functions, and error handling.
- Commands and tasks for the compiler: build, run, check, and test, with a
  problem matcher that turns compiler diagnostics into editor problems.
- A status bar item showing the language server state. Click it to open the
  VA output channel.

The extension does not reimplement any language feature in the client.
Everything semantic comes from the server, so what the editor shows matches
what the compiler does.

## Requirements

You need the `va` binary. The extension finds it in this order:

1. The `va.server.path` setting, if you set it.
2. A workspace build at `_build/default/src/main.exe`, which is where the VA
   repository itself puts the compiler. Open the VA repo and it just works.
3. A `va` binary on your `PATH`.

If none of those exist, the extension shows an error with shortcuts to the
settings and the output channel. Highlighting and snippets still work
without the binary.

## Install

From a packaged `.vsix` file:

```sh
code --install-extension va-lang-0.1.0.vsix
```

From source, in this directory:

```sh
npm install
npm run compile
npx --yes @vscode/vsce package
code --install-extension va-lang-0.1.0.vsix
```

For development, open this folder in VS Code and press F5 to launch an
Extension Development Host.

To verify the client and server together without VS Code, build the
compiler at the repository root, then run the integration test. It spawns
the real `va lsp` server and checks diagnostics, hover, definition,
completion, signature help, symbols, semantic tokens, rename, formatting,
and code actions over JSON-RPC:

```sh
npm run compile
npm run test:lsp
```

## Commands

| Command | What it does |
| --- | --- |
| `VA: Build` | Runs `va build` as a task. With a `.va` file in focus it builds that file, otherwise the package entry. |
| `VA: Run` | Runs `va run` as a task, same entry rule as build. |
| `VA: Check` | Runs `va check` as a task: type-check without building. |
| `VA: Test` | Runs `va test` as a task: runs `test "..."` blocks. |
| `VA: Format Document` | Formats with the language server, using `va fmt` rules. |
| `VA: Restart Language Server` | Stops and restarts `va lsp`. |
| `VA: Show Language Server Output` | Opens the VA output channel. |
| `VA: Show Version` | Runs `va --version` and shows the result. |

You can also write tasks by hand in `.vscode/tasks.json`. The task type is
`va`, with a required `task` property (`build`, `check`, `test`, or `run`),
an optional `file` entry path, and optional extra `args`:

```json
{
  "version": "2.0.0",
  "tasks": [
    {
      "type": "va",
      "task": "build",
      "args": ["--release-fast"],
      "group": { "kind": "build", "isDefault": true },
      "problemMatcher": ["$va"]
    },
    {
      "type": "va",
      "task": "test",
      "args": ["--filter", "parser"],
      "group": "test",
      "problemMatcher": ["$va"]
    }
  ]
}
```

For `va run`, program arguments go after a `"--"` element in `args`, exactly
as on the command line.

## Settings

| Setting | Default | Meaning |
| --- | --- | --- |
| `va.server.path` | `""` | Path to the `va` binary, used for both the language server and the build, run, check, and test tasks. Empty means auto-discover, as described above. Supports `${workspaceFolder}` and a leading `~`. If set but not an executable file, the extension reports an error instead of silently using a different binary. |
| `va.server.args` | `["lsp"]` | Arguments passed to the binary to start the language server over stdio. The default is correct when `va.server.path` points at the `va` binary. Only change this for a wrapper script. |
| `va.trace.server` | `"off"` | Trace client and server communication in the VA output channel: `off`, `messages`, or `verbose`. Applies immediately. |
| `va.format.onSave` | `false` | Format VA documents on save with the language server formatter. Independent of `editor.formatOnSave`. |
| `va.check.onSave` | `false` | Run a `va check` task for the saved file after each save. The server already publishes diagnostics as you type, so this is an extra whole-program check. |
| `va.semanticHighlighting.enabled` | `true` | Use semantic tokens from the server on top of TextMate highlighting. Enforced in the client, so it applies immediately with no restart. |

Changing `va.server.path` or `va.server.args` restarts the server
automatically.

## Example

`examples/example.va` in this repository is a small valid VA program that
exercises structs, enums, error unions, optionals, slices, raw and fenced
strings, attributes, and `test` and `bench` blocks. It passes
`va check`, `va fmt --check`, and `va test`.

## Limitations

These are honest limits of the current server and client, not TODOs dressed
up as features:

- References and rename are lexer-based (strings and comments never match)
  and cover the defining file plus open files that import it, under each
  importer's own alias. Files that are not open are not searched, field and
  variant rename does not cover record-literal field names, and occurrences
  inside `"{name}"` format placeholders are not counted. Review a rename
  before trusting it across a large package. Renaming standard library
  members is refused.
- Member completion after `.` needs a receiver the server can resolve: an
  import alias, a type name, or a variable with a named type annotation
  (including field chains). A variable whose type is only inferred returns
  no member items rather than guesses.
- There are no inlay hints: the compiler does not yet expose inferred types
  for local bindings to the server, so hints would be guesswork. Types
  appear on hover instead.
- The publisher id in `package.json` is the placeholder `va-lang`. It must
  be replaced with the real marketplace publisher before publishing.
- One server process serves the whole window. Multi-root workspaces with a
  different `va` binary per folder are not supported yet.

## License

MIT. See `LICENSE`.
