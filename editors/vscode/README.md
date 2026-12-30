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
  formatting (the canonical `va fmt` rules, for the document, a selection,
  and on type: indent on Enter and closing-brace dedent), hover, go to definition, go to
  type definition, find references, rename with prepare rename, completion
  (see below), signature help (triggered by `(` and `,`),
  document symbols, workspace symbols, document highlight, folding ranges,
  selection ranges, semantic tokens (full, delta, and visible range),
  inlay hints, code actions
  (quick fixes, refactors, and source actions, below), call hierarchy,
  go to declaration and implementation, document links, and code lenses
  (below).
- Inferred types, from the typechecker rather than guesswork: an
  unannotated declaration shows its type next to the name as an inlay
  hint (`const scores: [3]i32` with the `: [3]i32` part rendered by
  the editor), a function or closure with no written return type
  shows it after the parameter list, and call arguments show the
  parameter name before each value (`clamp(value: 15, lo: 0, hi: 10)`
  with the names rendered by the editor). Hover, completion, and
  symbols carry the same resolved types. Array lengths always render
  when known, including lengths written as a `comptime const`. Tuple
  types render as written (`[i32, str]`), hovering a tuple index or
  an index expression shows the member type (`pair.0:
  backdrop.Backdrop`, `arr[0]: i32`), completion after a tuple
  receiver offers its indices with their types, and a type-value
  binding spells the type it names (`const Ints =
  collections.List(i32)`). Union switch payload bindings show the
  case type (`ok: i32`, `err: ParseError`). Struct and enum hover
  shows the shape (fields with visibility and types, variants with
  payloads, first 12 then a count of the rest), and an import
  binding shows a `: module` inlay hint with its public members
  listed in hover.
  Hints stay quiet where they would only repeat the code: named
  arguments, an argument that already spells the parameter name,
  method receivers, type arguments, the `fmt` template argument, and
  an inferred `void` return get no hint. Rest arguments are the
  exception that proves the rule: the first argument collected by a
  rest parameter is labelled with the parameter as written, so
  `total(100, 1, 2, 3)` reads `total(base: 100, ...xs: 1, 2, 3)`,
  and later elements stay unlabelled rather than repeating the name
  on every value. A spread argument fills the whole rest parameter,
  so it reads `total(base: 100, xs: ...ys)`, unless the spread
  already spells the parameter name. A bare `...` on an `extern`
  declaration and a destructuring rest parameter have no name to
  show. Ordinary parameters, rest parameters included, require a
  written type in VA, so there is nothing to infer there;
  destructuring parameter names do show their type, and hover shows
  a rest parameter with its element type (`...xs: i32`).
  `va.inlayHints.parameterNames` turns the call-site names off on
  their own.
- Intrinsics are first-class in the editor, with complete typed
  signatures in hover, completion, and signature help:
  `@offset_of(T: type, field: name): usize`, `@clz(x: T): T`,
  `@variant_of(value: enum): str`. Where a cast target comes from the
  expected type, the signature names it `T` and the hover says where
  `T` comes from. Intrinsic arguments get parameter-name inlay hints
  like function calls (`@rotate_left(x: value, n: 3)` with the names
  rendered by the editor, `@offset_of(T: Point, field: y)`), with the
  same noise rules and the same `va.inlayHints.parameterNames`
  switch; `@import` gets no hint, since its string literal path
  needs no label.
- Call hierarchy (right-click, Show Call Hierarchy) works across the
  workspace, including callers in files that are not open: incoming
  calls are verified against the declaration like references are, and
  outgoing calls cover imported and standard library functions,
  methods, generic templates, payload variant constructors such as
  `Shape.Circle(radius: 1.0)`, and closure bindings. Recursion and
  mutual recursion show up as ordinary edges. Intrinsics and
  compiler-provided members such as `fmt.println` have no source
  declaration, so they get no call hierarchy item rather than a fake
  one. Go to declaration follows an alias to the original: a type
  alias to the type it names, a binding that aliases a function to
  that function, and an import alias or re-export to the imported
  file. Go to implementation covers what VA has instead of
  interfaces: a type alias to its concrete type, an enum to its
  variants and a variant or error member back to its enum, a generic
  or type-function instantiation such as `collections.List(i32)` to
  its template, and a vtable-shaped struct such as `io.Writer` or
  `mem.Allocator` to the functions that produce a value of it. An
  ordinary function or struct has no implementation meaning and
  returns nothing. Document links make `@import` paths clickable
  (relative files, standard library packages, and manifest
  dependencies), along with dotted names in backticks in doc comments
  that resolve, such as `` `collections.List` ``, and URLs in
  comments. A broken import gets no link.
- Code actions in the lightbulb, the refactor menu, and the source
  action menu. Quick fixes cover the diagnostics with one honest
  mechanical fix: remove an unused import or function, rename an
  unused constant or parameter with a leading underscore, correct a
  name, module member, field, variant, or type to the one near
  candidate, import the module that exports a missing name (or add a
  missing module import), add the missing switch arms for an enum,
  error enum, error union, or optional with an `unreachable`
  placeholder body, add a placeholder `return unreachable`, remove a
  duplicate switch arm, and remove a statement after a diverging
  one. Refactors add a type annotation or return type from the
  inferred type (a destructuring pattern is annotated as a whole),
  remove a redundant annotation only when the type stays the same
  without it, extract a selected expression into a `const` before
  its statement, and inline a single-use pure binding. Every
  refactor is probed against the compiler before it is offered, so
  an edit that would change a type or break the file is not shown.
  Source actions are fix all safe problems (removing unused imports,
  the safe subset), format document, and organize imports. Extract
  function is not offered yet: the editor cannot yet prove
  free-variable types, mutation, and control flow for a top-level
  function, so it does not guess.
- Code lenses sit above declarations. `Run` above `fn main` (including
  `pub fn main`) runs that file as a task, saving it first if it has
  unsaved changes. `Run test` and `Run bench` above `test` and `bench`
  blocks run that block by name filter (`va test --filter` matches a
  substring of the name, or a tag); when the filter would also pull in
  other blocks, the lens says so, for example
  `Run 2 tests matching "addition works"`, instead of pretending to run
  one. Functions, structs, enums, error enums, variants, error members,
  type aliases, and constants show a reference count, computed lazily
  when the lens is shown rather than by scanning the workspace when the
  file opens, using the same verified search as find references; the
  declaration itself is not counted, and clicking opens the references
  view. `main` gets the Run lens and no count. Settings:
  `va.codeLens.enabled`, `va.codeLens.run`, `va.codeLens.test` (test and
  bench lenses), and `va.codeLens.references`, all on by default and
  applied immediately; VS Code's own `editor.codeLens` must also be on.
- Enums and error enums are first-class in the editor. Hovering a
  variant, at its declaration, a qualified use (`Color.Green`), a
  shorthand use (`.Green`), a switch pattern, or a payload constructor
  (`Shape.Circle(radius: 1.0)`), shows one terse line, the binding
  style plus the value VA assigns (`Green: Color = 5`,
  `Circle(radius: f64): Shape = 0`, `Empty: ParseError = 0`), with the
  doc comment below when there is one and nothing else. Hovering the
  enum itself shows `enum Color`, or `enum(error) ParseError` for an
  error enum, backing type included when written, plus its doc
  comment.
  Payload bindings in a switch show their payload type as an inlay
  hint (`case Shape.Circle => |radius: f64|` with the type rendered by
  the editor), signature help covers payload constructors including
  the shorthand form, and document and workspace symbols nest variants
  under their enum with the qualified name as detail. Go to definition,
  go to type definition, references, and rename cover shorthand,
  qualified, and pattern uses, payload field names, and error members
  in union annotations.
- Completion knows the context. After a dot it offers fields, methods,
  and variants for inferred receivers too (a copy, a call result, an
  index, a for-loop variable, a generic instantiation such as
  `collections.List(i32)` with type arguments substituted), plus `len`
  for `str`, slice, and array receivers. Optional and error-union
  receivers offer nothing, because VA rejects member access on them;
  unwrap with `.?` or `?` first. A leading dot offers shorthand
  variants from the expected type (annotation, return, assignment,
  argument, record field, error union), payload constructors insert
  field placeholders (`Circle(radius: $1)`), and switch arms offer the
  variants no case covers yet. Named argument and record field names,
  attributes inside `#[...]`, types in type position, import paths,
  and all 26 intrinsics after `@` complete in place. Public members of
  standard library packages and workspace modules you have not imported
  appear by name and add the import binding when chosen; a module
  already imported under another alias is offered qualified under that
  alias instead. The initial list is lean (label, kind, signature);
  highlighting an item resolves its documentation.
- Automatic `va.toml` intellisense, with no schema declaration to
  write. Opening a manifest gives section and key completion with
  documentation, enum and target-triple values, path completion for
  `entry`, `bin`, path dependencies, and alias targets, hover for
  every section and key, document symbols, go to definition into a
  dependency package, and quick fixes such as renaming `[native]`
  to `[link]`. Diagnostics use the manifest resolver's own wording,
  because the schema is data in the compiler shared by the resolver
  and the server. Hover and completion documentation show a
  concrete example under the description of every section and key.
  Only files named `va.toml` are claimed, in the client selector
  and again in the server; other TOML files get nothing from this
  server and stay with your TOML extension, and a manifest buffer
  never gets VA language suggestions. There is no manifest
  formatter, on purpose: reformatting would destroy comments and
  layout choices.
- Snippets for functions, structs, enums, error enums, control flow, `test`
  and `bench` blocks, `defer` and `errdefer`, imports, unsafe blocks,
  comptime constants, type functions, extern functions, and error handling.
- Commands and tasks for the compiler: build, run, check, test, and bench, with a
  problem matcher that turns compiler diagnostics into editor problems.
- A status bar item showing the language server state. Click it to open the
  VA output channel.

The extension does not reimplement any language feature in the client.
Everything semantic comes from the server, so what the editor shows matches
what the compiler does. Diagnostics load the same import graph as
`va check`, including standard library sources and manifest dependencies,
so member expressions resolve in the editor exactly as they do in the
compiler. A broken dependency reports one diagnostic on the import in the
importing file, and fixing it clears the importer automatically.

## Requirements

You need the `va` binary. The packaged extension (`.vsix`) does not bundle
a language server, so installing the extension alone is not enough: the
server is the `va` binary itself, run as `va lsp`. The extension finds it
in this order:

1. The `va.server.path` setting, if you set it.
2. A build at `_build/default/src/main.exe` (the `va.exe`, `main`, and `va`
   name variants are also checked) in a workspace folder or any folder
   above it, nearest first, then a `va` binary directly in one of those
   folders. The search above the workspace folder means opening a
   subfolder of the VA repository, such as `editors/vscode` or
   `stdlib/fmt`, still finds the build at the repository root.
3. A `va` binary on your `PATH`.

If none of those exist, the extension shows an error with shortcuts to the
settings and the output channel, and the status bar shows `VA not found`.
Basic syntax highlighting and snippets still work without the binary, but
go to definition (ctrl-click), hover, completion, diagnostics, and
semantic highlighting do not. That degraded state is easy to mistake for
the extension working poorly, so check the status bar first whenever
language features seem missing.

A binary that is too old is the other trap. An old `va` still starts as a
server, but features it does not advertise quietly do nothing. The
extension checks the capabilities the server advertises on startup,
including the sub-capabilities behind them (completion and code lens
resolve, the code action kinds, semantic token range and delta, rename
prepare, workspace folder notifications), and warns naming only the
features the missing capabilities actually gate: a server missing only
inlay hints still does ctrl-click, hover, completion, and semantic
highlighting, and the warning says so. The
status bar shows `VA stale`. The fix is to rebuild `va`, as described
under Install. If the binary in use is a copy outside the repository,
for example `~/.local/bin/va` on your PATH, `dune build` alone does not
update it: replace or symlink that copy to the fresh
`_build/default/src/main.exe`, or set `va.server.path` to that file.

## Install

Build the server first, and rebuild it every time you pull new VA code.
The extension and the binary move together: a new extension with an old
binary, or the reverse, gives you the degraded behavior described above.

```sh
# In the VA repository root:
git pull
dune build
```

Then install the extension from a packaged `.vsix` file:

```sh
code --install-extension --force va-lang-0.1.1.vsix
```

Then reload the VS Code window (`Developer: Reload Window` from the
command palette) so the new extension and server start cleanly. If you
only rebuilt the binary, `VA: Restart Language Server` from the command
palette is enough; it re-runs server discovery, so it picks up a binary
built or a `va.server.path` change made since the last start.

To confirm the server is really running, check all three:

1. The status bar (bottom left) shows a check mark next to `VA`, not
   `VA stale`, `VA not found`, or an error. Hover it: the tooltip names
   the exact binary path in use.
2. The `VA` output channel (`View: Output`, then pick `VA`, or click the
   status bar item) logs `Server discovery: using ...`, the binary path,
   and a `Server capabilities` line with `yes` for every provider it
   lists, `definitionProvider`, `semanticTokensProvider`,
   `completionProvider`, and `hoverProvider` among them.
3. In a `.va` file, hovering a name shows its type, and ctrl-click (or
   `F12`) on a function or type name jumps to its definition. Colors
   should vary by kind: types, functions, parameters, and properties get
   distinct semantic colors on top of the basic syntax highlighting.

If discovery picks the wrong binary, or you keep `va` somewhere unusual,
set the path explicitly in settings:

```json
{
  "va.server.path": "/path/to/va/_build/default/src/main.exe"
}
```

Changing `va.server.path` restarts the server automatically.

From source, in this directory:

```sh
npm install
npm run compile
npx --yes @vscode/vsce package
code --install-extension --force va-lang-0.1.1.vsix
```

For development, open this folder in VS Code and press F5 to launch an
Extension Development Host. `npm run compile` produces the minified
bundle that ships in the `.vsix`; `npm run watch` rebuilds the same
entry point unminified, which is easier to read while debugging.

To verify the client and server together without VS Code, build the
compiler at the repository root, then run the integration test. It spawns
the real `va lsp` server and checks diagnostics, hover, definition,
completion, signature help, symbols, semantic tokens, rename, formatting,
and code actions over JSON-RPC:

```sh
npm run compile
npm run test:lsp
npm run test:diagnostics
```

The diagnostics test compares `va check` against the diagnostics the
server publishes, for every standard library package and for synthetic
projects with nested member expressions, diamond and re-exported imports,
and manifest dependencies.

## Commands

| Command | What it does |
| --- | --- |
| `VA: Build` | Runs `va build` as a task. With a `.va` file in focus it builds that file, otherwise the package entry. |
| `VA: Run` | Runs `va run` as a task, same entry rule as build. |
| `VA: Check` | Runs `va check` as a task: type-check without building. |
| `VA: Test` | Runs `va test` as a task: runs `test "..."` blocks. |
| `VA: Bench` | Runs `va bench` as a task: runs `bench "..."` blocks. |
| `VA: Format Document` | Formats with the language server, using `va fmt` rules. |
| `VA: Quick Fix` | Opens the quick fix menu at the cursor. |
| `VA: Refactor` | Opens the refactor menu at the cursor or selection. |
| `VA: Source Action` | Opens the source action menu (fix all, format, organize imports). |
| `VA: Restart Language Server` | Stops and restarts `va lsp`. |
| `VA: Show Language Server Output` | Opens the VA output channel. |
| `VA: Show Version` | Runs `va --version` and shows the result. |

You can also write tasks by hand in `.vscode/tasks.json`. The task type is
`va`, with a required `task` property (`build`, `check`, `test`, `bench`, or `run`),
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

## Multi-root workspaces

One server process serves the whole window, including every folder of a
multi-root workspace. The client sends all workspace folders to the server
at startup and forwards folder additions and removals as they happen; the
server resolves standard library sources against every root, so a folder
that contains the VA repository makes `fmt`, `collections`, and the rest
resolve for files in the other folders too, and adding that folder to an
open window fixes resolution without a restart. The status bar tooltip
names the folders the one server serves.

The server binary comes from the first folder's `va.server.path` setting
and discovery. Tasks are per folder: `VA: Build` and friends run with the
binary resolved for the folder the file belongs to (its folder setting,
with `${workspaceFolder}` meaning that folder, then discovery from that
folder), and the task picker offers a build, check, test, bench, and run
task scoped to each folder. So a folder pinned to a different `va` still
builds and tests with it. What is not supported is a separate language
server process per folder: if folders resolve different binaries, the
output channel says which one the window server uses and which folders
differ, rather than silently picking one. Language settings such as
inlay hints and code lenses already apply per file, so folder settings
for those work as expected.

## Settings

| Setting | Default | Meaning |
| --- | --- | --- |
| `va.server.path` | `""` | Path to the `va` binary, used for both the language server and the build, run, check, and test tasks. Empty means auto-discover, as described above. Supports `${workspaceFolder}` and a leading `~`. If set but not an executable file, the extension reports an error instead of silently using a different binary. |
| `va.server.args` | `["lsp"]` | Arguments passed to the binary to start the language server over stdio. The default is correct when `va.server.path` points at the `va` binary. Only change this for a wrapper script. |
| `va.trace.server` | `"off"` | Trace client and server communication in the VA output channel: `off`, `messages`, or `verbose`. Applies immediately. |
| `va.format.onSave` | `false` | Format VA documents on save with the language server formatter. Independent of `editor.formatOnSave`. |
| `va.check.onSave` | `false` | Run a `va check` task for the saved file after each save. The server already publishes diagnostics as you type, so this is an extra whole-program check. |
| `va.semanticHighlighting.enabled` | `true` | Use semantic tokens from the server on top of TextMate highlighting. Enforced in the client, so it applies immediately with no restart. |
| `va.inlayHints.enabled` | `true` | Show inlay hints: inferred types next to declarations and after parameter lists, and parameter names before call arguments. No restart needed. VS Code's own `editor.inlayHints.enabled` setting must also be on. |
| `va.inlayHints.parameterNames` | `true` | Show the parameter name before each call argument. Turn off to keep only the inferred-type hints. No restart needed. |
| `va.codeLens.enabled` | `true` | Show code lenses above declarations. No restart needed. VS Code's own `editor.codeLens` setting must also be on. |
| `va.codeLens.run` | `true` | Show the Run lens above `fn main`. No restart needed. |
| `va.codeLens.test` | `true` | Show Run test and Run bench lenses above `test` and `bench` blocks. No restart needed. |
| `va.codeLens.references` | `true` | Show reference-count lenses above declarations. No restart needed. |

Changing `va.server.path` or `va.server.args` restarts the server
automatically.

## Example

`examples/example.va` in this repository is a small valid VA program that
exercises structs, enums, error unions, optionals, slices, raw and fenced
strings, attributes, and `test` and `bench` blocks. It passes
`va check`, `va fmt --check`, and `va test`.

## Troubleshooting

### Ctrl-click does nothing, and highlighting is mostly one color

This almost always means the language server is not running, or the
binary it found is too old. Without the server you only get basic
TextMate syntax highlighting, which colors far less than the semantic
highlighting the server provides, and there is no definition provider
for ctrl-click to jump with. Work through this in order:

1. Look at the status bar. `VA not found` means no binary was
   discovered. `VA stale` means a binary started but did not advertise
   go to definition, semantic tokens, completion, hover, or inlay hints. An error
   icon means the binary failed to start, or `va.server.path` points at
   something that is not an executable file.
2. Open the `VA` output channel (click the status bar item). It names
   the binary path in use, how it was found, the capabilities the
   server advertised, and, when nothing was found, every location
   discovery searched.
3. Rebuild the server: pull the latest VA and run `dune build` in the
   repository root, so `_build/default/src/main.exe` is current. A
   `.vsix` install does not update the binary for you, and neither does
   `dune build` update a copy on your PATH such as `~/.local/bin/va`:
   replace or symlink that copy to `_build/default/src/main.exe`, or
   set `va.server.path` to it.
4. Run `VA: Restart Language Server`. It re-runs discovery, so it finds
   the freshly built binary even if you opened a subfolder of the
   repository. If the status bar still does not show a check mark,
   reload the window (`Developer: Reload Window`).
5. If discovery still finds the wrong binary (for example an old `va`
   earlier on your `PATH`), set `va.server.path` to the current binary
   explicitly, as shown under Install.
6. If the status bar shows a check mark and the output channel reports
   all capabilities present, check that `va.semanticHighlighting.enabled`
   is `true` and that your color theme distinguishes semantic token
   types. Some themes render most semantic types in near-identical
   colors even when the server is working.

### The server worked yesterday and stopped after pulling

Pulling updates the extension source and the compiler source, but not
the built binary or the installed extension. Run `dune build`, reinstall
the `.vsix` if the extension changed, then reload the window.

### Clicking a code lens says a command is not found

Errors like `command 'va.runTest' not found` or
`command 'va.showReferences' not found` mean the window is running an
older installed extension against a newer server: the server emits
lenses naming commands the old client never registered. Reinstall the
current package with `code --install-extension va-lang-0.1.1.vsix
--force`, then reload the window (`Developer: Reload Window`). A
same-version reinstall does not swap extension code in a running
window, so the reload is not optional.

## Limitations

These are honest limits of the current server and client, not TODOs dressed
up as features:

- Range formatting is whole-file formatting with the changed region
  applied: the VA formatter has no partial mode, so Format Selection
  returns the one changed region when it intersects the selection
  (which can extend past a small selection), and nothing when the
  selection is already formatted. On-type formatting only indents on
  Enter (bracket depth, case arm bodies, brace pairs) and dedents a
  closing brace typed at the start of a line; it does not reflow
  continuation lines. Diagnostics are push-only, with no pull
  provider, because the server already publishes on open, edit, save,
  and watched-file changes and a pull would double-report in VS Code.
  Semantic tokens mark constants, import aliases, and enum variants
  readonly and standard library members defaultLibrary; there is no
  deprecated modifier yet, because declaration records do not carry
  deprecation.
- Code lens reference counts use the same verified workspace search as
  references and rename, with the same limits below, and a use the
  server cannot resolve is not counted. Struct and payload fields get
  no lens, and neither do locals or parameters. A test or bench block
  the command line runner cannot see (it collects blocks written as
  `test "name" {` at the start of a line) gets no Run lens rather than
  one that would run nothing.
- References and rename search the workspace, not just open files: the
  workspace folders, the package containing the file (its `va.toml` and
  path dependencies), and open buffers. Importers are covered under
  whatever alias they chose, including names reached through a re-export,
  and record literal and pattern field names, named arguments, and
  `"{name}"` format placeholders count. Each candidate is verified
  against the declaration, so shadowed bindings and same-named members
  of other types do not match, and strings and comments never match
  outside format placeholders. The search skips `_build`, version
  control and hidden directories, and paths matched by simple
  `.gitignore` patterns, and it caps out at 4,000 files of at most
  2 MB each. A use the server cannot resolve (the same limit as
  go-to-definition) is left alone rather than guessed at, and renaming
  standard library members is refused.
- Member completion after `.` needs a receiver whose type the server can
  determine, from an annotation, an initializer shape, or the
  typechecker. A receiver it cannot type returns no member items rather
  than guesses. An error in another declaration no longer blocks a
  receiver the typechecker can still prove; a receiver that depends
  on the error returns no member items until it is fixed.
- Inferred types come from the typechecker. In a file with a type
  error, hints and hover types that do not depend on the error still
  show: an error in one function keeps the inferred types in the
  others, a broken switch arm keeps the other arms' payload hints,
  and an error-union binding keeps its type. Anything that depended
  on the error shows no type rather than a guessed one, including a
  binding initialized from a broken one and a return type inferred
  from a broken body. The limits of that recovery: it works at
  statement granularity, so a broken switch scrutinee or loop
  iterable loses that construct's payload and loop-variable hints
  (other declarations keep theirs), a file with errors in very many
  places can exceed the recovery budget and show no recovered types,
  and workspace symbol search does not recover types in broken files
  (document symbols and hover do). Annotated declarations never get
  a hint, since the type is already written.
- A shorthand variant (`.Green`) resolves from the expected type a
  binding annotation, return type, assignment target, argument
  parameter, record field, or comparison supplies, or when exactly one
  visible enum declares that variant. Where none of those names an
  enum and two visible enums declare the same variant name, it is left
  unresolved rather than guessed. The compiler also
  rejects some shorthand forms today, a shorthand payload constructor
  and a shorthand error member returned from an error-union function;
  the editor resolves those names for hover and rename, but the
  diagnostic stands until the compiler accepts the form.
- Code actions only cover what the editor can prove. There is no
  extract function, inline only handles a single-use pure binding,
  extract variable only handles a selection that can move before its
  statement without changing what runs, and a diagnostic with no
  mechanical fix (a wrong argument count, a type mismatch, a
  deprecated name whose replacement is free text) gets no quick fix
  rather than a guess. Local variables get no unused warning from
  the compiler today, so there is no unused-local quick fix either.
  An optional switch gets an `else` arm for the null case, because
  `case null` does not parse in VA today.
- One server process serves the whole window (see Multi-root workspaces
  above). A different language server binary per folder is not supported;
  per-folder binaries apply to tasks only. Loose `.va` files outside every
  workspace folder still get language features, resolved from the file's
  own package and the window's roots.
- The extension is not on the VS Code marketplace, and the publisher id in
  `package.json` is the placeholder `va-lang`; it must be replaced with
  the real marketplace publisher before publishing. Installing the
  packaged `.vsix` is the supported route today.
- The `.vsix` does not bundle the `va` binary, so the extension alone is
  not enough: you need a built or installed `va`, as described under
  Requirements, and you must rebuild it when you pull new VA code.
- There is no debugger integration (no debug adapter) and no Test
  Explorer integration: `test` and `bench` blocks run through tasks and
  code lenses, and debugging is `va build -g` plus `gdb` or `lldb`.
- The extension needs a trusted workspace with files on disk. Restricted
  mode and virtual workspaces are not supported, because the extension
  runs the `va` binary it discovers in or above the workspace.

- Call hierarchy and implementation search the same workspace scope
  as references. A call through a value the server cannot resolve to
  a declaration (a callback parameter, a function stored in a field)
  has no outgoing item, a call inside an anonymous closure is
  attributed to the enclosing named function, and vtable providers
  outside the workspace and the struct's own file are not listed, so
  `mem.Allocator` does not list providers from other packages.
  Document links in doc comments need a dotted name that resolves;
  a bare name in backticks is not linked.

## License

MIT. See `LICENSE`.
