# D-ECO-8 — Editor support

**Status:** Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20)
**Date:** 2026-12-20 
**Supersedes:** — 
**Superseded by:** — 

## Context

The Nyx language needs first-class editor support to provide a smooth development experience.  At a minimum editors should offer:

* **Syntax highlighting** – based on the official tree-sitter-nyx grammar.
* **Structural selection / textobjects** – selection of language constructs (e.g., a whole function, a block, a union type) rather than plain text.
* **Language Server Protocol (LSP) server** that implements diagnostics, hover, go-to-definition, type definition, rename, completion, signature help, semantic tokens, and code actions surfacing machine-applicable `nyx fix` patches.
* **Reference implementation** – a VS Code extension that ships with the LSP server and serves as the canonical client.

Other editors (e.g., Vim, Emacs, Sublime) can be built on top of the same LSP server; they are community-maintained but must interoperate with the reference server.

## Options considered

| Option | Description | Pros | Cons |
|--------|-------------|------|------|
| **A — Reference-only** | Ship only a VS Code extension that talks to a pre-built LSP server (the server is maintained outside the Nyx repo). | Minimal repository burden; VS Code users get a ready-made experience. | Community editors may be out-of-sync with the language server; no guarantee of up-to-date grammar or server implementation. |
| **B — Full reference stack** (the current proposal) | Ship an official tree-sitter-nyx grammar, an official LSP server (`nyx lsp`, part of the nyx toolchain), and a reference VS Code extension that ships with the server. | Guarantees that grammar, server, and client are in sync; community editors can reuse the exact same server and grammar; clear source of truth for semantics. | Higher maintenance burden; requires coordination to keep the server, grammar, and extension in sync. |
| **C — Community-driven only** | No reference implementation; any editor can implement its own LSP server and grammar. | Lowest barrier for new editors; no central maintenance overhead. | Fragmentation; inconsistent semantics; harder for users to know which features are guaranteed. |

## Decision

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** Option B (full reference stack) is adopted as the official editor support model: an official tree-sitter-nyx grammar, an official LSP server (`nyx lsp`) built on the compiler frontend, and a reference VS Code extension that ships with the toolchain.

## Amendments

- **Decouple LSP server from tree-sitter:** Tree-sitter is a GLR parser suited for fast, incremental client-side syntax highlighting, folding, and structural selection — not a compiler frontend. The reference LSP server (`nyx lsp`) must reuse the compiler's own lexer, parser, name resolver, and type checker (per D-CMP-8 and D-ECO-1 alignment) so diagnostics, hover types, and go-to-definition match `nyxc` 100%. The official tree-sitter-nyx grammar is maintained from the normative EBNF (D-ECO-1) and verified in CI against `spec/tests/` so client-side highlighting never drifts from the compiler.

- **Fix minimum capability list:** Client-side tree-sitter features (syntax highlighting, indentation, structural textobjects) are separate from LSP server capabilities: `textDocument/selectionRange`, `publishDiagnostics` (backed by D-DIA-1–D-DIA-5), hover, definition, type definition, rename, completion, signature help, semantic tokens, and codeAction surfacing machine-applicable `nyx fix` patches (D-DIA-3 / D-DIA-4 alignment). Remove the duplicate go-to-definition entry from the Context bullet list.

- **Align versioning with the toolchain and language editions:** The LSP server speaks standard Language Server Protocol (LSP 3.17+) and ships version-locked with the nyx toolchain (`nyx lsp`), avoiding cross-version server/compiler skew. `tree-sitter-nyx` is versioned independently under SemVer (D-ECO-6): minor bumps for additive 1.x syntax and major bumps only when edition-level syntax changes (D-ECO-5) alter the grammar, with standard deprecation rules (D-ECO-7).

- **Fix community-editor consequence:** Community editors do not implement an LSP server — they wire their existing LSP client to `nyx lsp` and load tree-sitter-nyx.

## Why

A single source of truth for grammar, diagnostics, and language semantics avoids semantic drift across editors and gives every editor — including proprietary ones — a reliable, consistent Nyx experience.

## Consequences

- **Easier:** Developers get consistent IDE experience across editors, reliable diagnostics, structural navigation, and machine-applicable migrations via `nyx fix` directly in the editor.
- **Harder:** The reference LSP server and tree-sitter grammar must be kept in sync with the compiler frontend, requiring dedicated maintenance.
- **Harder:** Community editors must wire their LSP client to `nyx lsp` and load tree-sitter-nyx rather than writing a custom server.

## Open questions

- **Q-ECO-1:** Is there a formal RFC process, and where do proposals live — `docs/decisions/` or a separate repository?
- **Q-ECO-2:** What is the first release that promises source compatibility — 0.1, 0.5, or 1.0?
- **Q-ECO-3:** Is there a second implementation goal (a compiler in Nyx itself, or an interpreter), and does the spec need to be written for it?
- **Q-ECO-4:** How are security issues in the compiler and standard library handled?

## Open sub-questions (resolved)

- **Q-ECO-8-1 — Ownership & release schedule:** `nyx lsp` ships in the main toolchain release train; tree-sitter-nyx and the VS Code extension release alongside compiler minor and edition updates.
- **Q-ECO-8-2 — Community editor support:** Publish standard `queries/` (highlights.scm, locals.scm, textobjects.scm), document the stdio `nyx lsp` entrypoint, and validate tree-sitter-nyx against `spec/tests/` in CI.
- **Q-ECO-8-3 — Licensing:** License tree-sitter-nyx, `nyx lsp`, and the reference VS Code extension under permissive OSI terms (MIT / Apache-2.0) so both open-source and proprietary editors can bundle them freely.

**Note:** All open sub-questions are now resolved.