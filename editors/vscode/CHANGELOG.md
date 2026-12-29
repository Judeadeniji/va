# Changelog

## 0.1.1

- Diagnostics parity: the server now loads the same import graph as `va check` (standard library sources, manifest dependencies, transitive imports), so member expressions no longer report missing members or unresolved types that the compiler accepts. A broken dependency is one diagnostic on the import instead of a cascade, and fixing a dependency republishes its importers. Reinstalling this same version needs `code --install-extension --force va-lang-0.1.1.vsix`, and the server binary must be rebuilt with `dune build` after pulling.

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
