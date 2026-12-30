# 0091 Package resolver (Gate 2)

Status: Accepted, implemented 2026-12-30.

The manifest determines entry points. `entry` is the importer face,
`bin` the executable root, defaults preserve existing packages.
One canonical package model (manifest, root, entry, bin, kind,
dependencies, identity) feeds driver, dependency and stdlib imports,
typechecker identity, LSP, extension (through `va package --json`),
templates, registry publishing, and group testing.

Compatibility is staged: current minor 0.1.0, warnings become errors
in 0.2.0. `[package]` entry (migrated by `va fix va.toml`), subpath
imports, both-files ambiguity, and previously ignored dependency
`entry` keep legacy behavior with warnings until 0.2.0.

Identity is the resolved package instance, never import spelling or
alias. Aliases may differ from manifest names. Nested manifests are
package boundaries; relative imports never cross them. Unknown
manifest keys warn with suggestions; `x-` top-level keys are opaque
extensions. Gates 3 (re-exports), 4 (method backing), and 5 (stdlib
split) are separate and not part of this decision's implementation.
