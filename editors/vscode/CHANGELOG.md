# Changelog

## 0.1.1

- References and rename now search the whole workspace, including files that are not open: importers under any alias, names reached through re-exports, record literal and pattern field names, named arguments, and `"{name}"` format placeholders. Candidates are verified against the declaration, so shadowed bindings and same-named members of other types are left alone, and record shorthand expands instead of renaming the wrong side. The server binary must be rebuilt with `dune build` after pulling.

- Inlay hints now cover call arguments and return types: parameter names appear before argument values (`clamp(value: 15, lo: 0, hi: 10)`), skipping named arguments, same-name identifiers, rest and spread arguments, method receivers, type arguments, and the `fmt` template; a function or closure with no written return type shows the inferred one after the parameter list, except `void`, which stays unmarked. New `va.inlayHints.parameterNames` setting, on by default, turns the call-site names off on their own. Hover and hint tooltips no longer lecture: hover is the signature and doc comment, and hints carry no tooltip text.

- Inferred types are shown: unannotated `var`, `const`, and `comptime const` declarations, destructuring bindings, and for-loop variables display the type the typechecker inferred, as inlay hints next to the name and in hover, completion detail, and symbol detail. New `va.inlayHints.enabled` setting, on by default. Array types render their known length (`[3]i32`, including lengths written as a `comptime const`) instead of `[_]`. Generic types render in source form, for example `collections.List(i32)`. The server binary must be rebuilt with `dune build` after pulling, and reinstalling this same version needs `code --install-extension va-lang-0.1.1.vsix --force`.

- Diagnostics parity: the server now loads the same import graph as `va check` (standard library sources, manifest dependencies, transitive imports), so member expressions no longer report missing members or unresolved types that the compiler accepts. A broken dependency is one diagnostic on the import instead of a cascade, and fixing a dependency republishes its importers. Reinstalling this same version needs `code --install-extension va-lang-0.1.1.vsix --force`, and the server binary must be rebuilt with `dune build` after pulling.

- Ctrl-click fixed and widened: imported functions and standard library members (including `fmt.println`) jump to their source, import aliases open the imported file, paths with spaces work, and locals, parameters, fields, enum variants, and inferred receivers resolve scope-aware.
- Highlighting reworked: plain identifiers, parameters, fields, constants, and types are no longer left uncolored, keywords split by role, and semantic tokens no longer flatten strings, comments, and operators.
- Intrinsics are first-class: distinct highlighting, completion after `@` for all 22 intrinsics with signatures and unsafe notes, hover documentation, and signature help. Ctrl-click on an intrinsic deliberately does nothing, since there is no source definition; hover is the documentation.
- Server discovery searches folders above the workspace for a VA build, and a stale or missing server now warns clearly (status bar and popup) instead of silently degrading.

## 0.1.0

- Initial release.
- TextMate syntax highlighting for VA, including doc comments, raw and fenced strings, attributes, and intrinsics.
- Snippets for declarations, control flow, test and bench blocks, and error handling.
- Language server client for `va lsp` over stdio: diagnostics, formatting, hover, definition, type definition, references, rename, completion, signature help, document and workspace symbols, document highlight, folding, selection ranges, semantic tokens, and code actions, as advertised by the server.
- Commands and tasks for `va build`, `va run`, `va check`, and `va test`, with a problem matcher for compiler diagnostics.
- Server auto-discovery, status bar state, and settings for server path, trace, format on save, check on save, and semantic highlighting.
