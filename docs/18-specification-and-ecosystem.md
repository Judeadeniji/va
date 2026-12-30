# 18 — Specification and ecosystem

**Status:** Working draft. Nothing here is ratified.

## Scope

How the language is specified, how the specification is kept honest, and the
promises made to users about compatibility. This is the document that decides
what "VA 1.0" means.

## Specification

### D-ECO-1 — Shape of the spec

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** A normative specification in `spec/`, organized by area, with:

- Normative text for every rule, using MUST/SHOULD/MAY deliberately.
- A conformance test suite in `spec/tests/`, where each test names the rule it
  exercises.
- An appendix listing undefined behavior (see
  [16 Safety](16-safety.md)).
- A changelog per version, listing every normative change.

Informative material (tutorials, rationale) lives outside `spec/` and may
change freely.

**Amendments:**

- **EBNF + explicit precedence/associativity table:** Standard EBNF + separate operator table locked (no custom grammar DSL). The table covers prefix, infix, and postfix binding powers including ? error propagation and maps 1-to-1 onto recursive descent + Pratt parser.
- **Rule IDs + CI test metadata:** Stable `[area.topic.rule]` identifiers on every normative rule; conformance tests declare structured headers (`#[rule]`, expected outcome: pass / diagnostic code from D-DIA-2 / runtime trap) for CI traceability.
- **UB Appendix (16 Safety alignment):** Structured into three categories — Undefined Behavior (confined to unsafe/FFI boundaries, never reachable in safe code), Checked Runtime Traps (deterministic aborts like bounds checks or failing @int_cast(x)), Implementation-Defined Behavior (target-dependent details governed by D-CMP-5 target description).
- **Changelog edition tagging (D-MOD-6 alignment):** Each normative changelog item states whether it applies universally or is gated behind a specific language edition.

**Why.** Separating normative from informative is what lets a second
implementation exist without arguing about intent.

### D-ECO-2 — Grammar as a single source of truth

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `grammar/va.ebnf` is the only grammar. The documentation
generates its syntax sections from it, the parser tests are generated from it,
and the tree-sitter grammar is checked against it in CI.

**Why.** A grammar duplicated in prose, in the parser, and in an editor plugin
is three grammars that disagree. One file, three consumers.

**Amendment:** Close the open sub-question with **standard EBNF + explicit
precedence/associativity table** rather than inventing a custom grammar DSL.
Standard EBNF requires zero custom tooling to read, and an explicit
precedence/associativity table (covering prefix, infix, and postfix binding
powers, including `?` error propagation) maps 1-to-1 onto recursive descent +
Pratt parser.

### D-ECO-3 — Examples corpus

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** `examples/` contains runnable programs with
expected output, used by CI, by the documentation, and as the acceptance
test for new features. Every example must compile in debug and release-safe
modes.

**Why.** Examples that are not executed rot. Executed examples are a second
test suite that also happens to teach.

**Amendments:**

- **Close the directory-layout sub-question:** `examples/` is at the package
  root (alongside src/, vendor/, docs/). Support both single-file examples
  (e.g., examples/hello.va) and subdirectory examples (e.g.,
  examples/web_server/main.va) when an example needs helper modules.
- **External consumer visibility:** Code inside examples/ must compile
  against the package as an external consumer — able to import pub items
  from the package, never pub(pkg) / internal symbols.
- **Zero warnings and deterministic output (D-DIA-6 alignment):** CI must
  build examples/ with warnings denied; a uniform expected-output format
  (sidecar .stdout / .exit files or structured header directives) is
  required; nondeterministic output (wall-clock timestamps, random seeds,
  live network calls) is forbidden in CI-verified examples.
- **Cross-target CI behavior (D-CMP-5 alignment):** On native CI targets,
  examples are compiled and executed; on foreign cross-compilation
  targets, compilation is verified in debug and release-safe.
- **Boundary with spec/tests/ (D-ECO-1):** Keep examples/ focused on
  happy-path, idiomatic usage; exhaustive edge cases and expected compiler
  error codes (E0xxx) are handled in spec/tests/.

### D-ECO-4 — Reference implementation

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** The OCaml compiler is the reference implementation. Where the
spec and the implementation disagree, the spec wins and the compiler has a bug.

**Amendments:**

- **Versioning:** The OCaml compiler is versioned alongside the language
  specification; releases carry the same version numbers as the spec.
- **Authority:** The spec is authoritative over the implementation; any
  discrepancy indicates a compiler bug subject to verification.
- **Source inclusion:** The OCaml compiler source is included in the
  repository (e.g., in `tools/ocaml/` or via a pinned commit hash).
- **Cross-target support:** The reference implementation supports multiple
  target architectures (native, WebAssembly, etc.) as part of its official
  support matrix.
- **Test harness:** It includes a test harness validating examples and
  conformance tests pass against the reference implementation.

**Why.** This sentence is the difference between a spec and a description.

### D-ECO-5 — Language versions

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Language versions are `0.x` before 1.0, with
full iteration freedom: breaking changes are permitted across 0.x minor
bumps (0.1 → 0.2), with compatibility only guaranteed within a minor series
(0.x.0 → 0.x.1). After 1.0, semantic versioning applies: breaking changes
require a major version, and a major version may ship as an *edition* that
coexists with the previous one.

**Why.** Editions (Rust's model) let a codebase opt into breaking changes on
its own schedule, which is the only workable answer for a language with real
users.

**Amendments:**

- **Close the open sub-question:** 1.0 is the first release that promises
  long-term source compatibility. 0.5+ is an internal stabilization
  milestone toward 1.0, not a premature freeze.
- **Distinguish Compiler SemVer from Language Editions:** Compiler SemVer
  (1.x.y) is independent of Language Editions (e.g., 2027, 2030). New
  breaking changes ship as opt-in editions within the same 1.x compiler
  line, not as SemVer 2.0 drops of old editions. Packages on the latest
  edition must still compile dependencies pinned to older 1.0+ editions in
  the same build graph. Reserve a compiler SemVer 2.0.0 bump only if a
  legacy edition is formally retired.
- **Edition boundary definition:** An edition may alter surface syntax,
  new keywords, name-resolution defaults, and default lint/warning sets
  (D-DIA-6). Forbidden per-edition: ABI/calling conventions, core
  memory/type representations, no-NaN/no-undefined invariants, or
  cross-package type identity — so packages compiled under different
  editions interoperate seamlessly in the same binary (D-CMP-5).
- **Automated migration via va fix --edition:** Any breaking change in a
  new edition must ship with machine-applicable migration diagnostics
  (D-DIA-3) so upgrading a package’s declared edition is a mechanical
  `va fix --edition` step.
- **Std versioning and soundness-bugfix exceptions:** std ships with the
  toolchain and follows the same 1.x additive / edition-gated breaking
  policy, with explicit carve-outs for soundness and security bugfixes
  (such as closing a type-system or memory-safety hole) from the
  compatibility guarantee, documented in the normative changelog
  (D-ECO-1).

### D-ECO-6 — Compatibility matrix

| Thing | Stability |
| --- | --- |
| Language syntax and semantics | Semver after 1.0; editions for breaks |
| Standard library API | Ships with the toolchain; 1.x additive, edition-gated breaks |
| VA internal calling convention | Documented, versioned ABI (decision 0094); stable within an ABI version, explicit bump to change before 1.0, frozen at 1.0 |
| C / OS FFI ABI (`extern "c"`, `#[c]`) | Stable per target platform description |
| `std` ABI | Not stable across compiler releases |
| Default struct/union layout | Not stable across compiler releases; `#[c]` layout is the platform promise |
| Package manifest format | Stable after 1.0, additive changes only |
| Diagnostic codes | Stable; codes are never reused |
| CLI flags | Stable; new flags additive |
| Compiler internals | Not stable, ever |
| Lockfile format | Stable within a major version |

**Why.** Writing the table down prevents the argument later about whether a
particular break was allowed.

### D-ECO-7 — Deprecation

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** A deprecated item stays functional
for at least one minor release after the deprecation warning appears, and the
warning must name the replacement or migration path. Removal occurs only in a
later major version or a later edition (post‑1.0) where the feature is hidden
or removed via edition boundaries. The warning must specify either a concrete
replacement spelling or a clear migration rationale, and when the replacement
is a mechanical 1‑to‑1 rewrite, attach a machine-applicable `va fix`
suggestion (D-DIA-3). Packages use `#[deprecated(msg)]` with a stable warning
code (e.g., `W0xxx`), and the same annotation is exposed to third‑party
packages so ecosystem authors follow the same workflow as the standard library
(D-DIA-2, D-DIA-6). By default suppress deprecation warnings from third‑party
dependencies, surfacing only those in the active workspace; provide a scoped
suppression attribute for callers intentionally maintaining backward
compatibility.

## Ecosystem

### D-ECO-8 — Editor support

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20) with amendment.** Option B (full reference stack) is
adopted as the official editor support model: an official tree-sitter-va
grammar, an official LSP server (`va lsp`) built on the compiler frontend,
and a reference VS Code extension that ships with the toolchain.

**Amendments:**

- **Decouple LSP server from tree-sitter:** Tree-sitter is a GLR parser suited
  for fast, incremental client-side syntax highlighting, folding, and
  structural selection — not a compiler frontend. The reference LSP server
  (`va lsp`) must reuse the compiler's own lexer, parser, name resolver, and
  type checker (per D-CMP-8 and D-ECO-1 alignment) so diagnostics, hover types,
  and go-to-definition match `vac` 100%. The official tree-sitter-va grammar
  is maintained from the normative EBNF (D-ECO-1) and verified in CI against
  `spec/tests/` so client-side highlighting never drifts from the compiler.

- **Fix minimum capability list:** Client-side tree-sitter features (syntax
  highlighting, indentation, structural textobjects) are separate from LSP
  server capabilities: `textDocument/selectionRange`, `publishDiagnostics`
  (backed by D-DIA-1–D-DIA-5), hover, definition, type definition, rename,
  completion, signature help, semantic tokens, and codeAction surfacing
  machine-applicable `va fix` patches (D-DIA-3 / D-DIA-4 alignment).

- **Align versioning with the toolchain and language editions:** The LSP server
  speaks standard Language Server Protocol (LSP 3.17+) and ships version-locked
  with the va toolchain (`va lsp`), avoiding cross-version server/compiler
  skew. `tree-sitter-va` is versioned independently under SemVer (D-ECO-6):
  minor bumps for additive 1.x syntax and major bumps only when edition-level
  syntax changes (D-ECO-5) alter the grammar, with standard deprecation rules
  (D-ECO-7).

- **Fix community-editor consequence:** Community editors do not implement an
  LSP server — they wire their existing LSP client to `va lsp` and load
  tree-sitter-va.

### D-ECO-9 — Governance

**Accepted (user-ratified 2026-12-21, amended).** During the `0.x` cycle, VA operates under a **Project Lead (BDFL)** governance model with sole ratification authority over `docs/decisions/` and normative language changes. Proposals and ratified decisions use a single unified file lifecycle in `docs/decisions/`, eliminating separate `RFC-<n>` documents.

**Rules:**
- **Unified decision lifecycle (`D-<AREA>-<n>`):** Every proposal is a pull request adding `docs/decisions/000N-D-<AREA>-<n>-<title>.md` marked `Status: Proposed`. Upon ratification, the same file is updated in place to `Status: Accepted` (or `Rejected` / `Superseded`).
- **Ratification authority (`0.x`):** The Project Lead holds final ratification authority. Supermajority thresholds, fixed review SLAs, and automatic time-based rejections are omitted; proposals remain open until explicitly accepted, amended, deferred, or rejected.
- **Council scale-up trigger (`1.0+`):** Once VA reaches `1.0` or sustains at least three active core maintainers, governance may be amended via a `D-ECO` record to establish a maintainer council and formal voting rules.
- **Normative change gate:** No normative change to the language, compiler, or standard library may merge without (1) an accepted `D-<AREA>-<n>` record, (2) updated specification text, and (3) executable conformance test cases.
- **Security disclosure:** A root `SECURITY.md` defines a private vulnerability reporting channel; confirmed vulnerabilities ship as patch releases with published security advisories.
- **Brand and fork policy:** The "VA" name and official logo are reserved for the official language distribution and core tooling; forks must retain upstream attribution and distinguish themselves from official releases. Formal trademark registration is deferred until `~1.0`.
- **Root governance file:** `GOVERNANCE.md` at the repository root (linked from `README.md`) summarizes the `0.x` workflow and points to `docs/decisions/`.

## Open questions

- **Q-ECO-1** (Closed 2026-12-20 by D-ECO-9) Proposals live in the main
  repository under `docs/decisions/`; any change touching normative
  semantics requires a decision record plus `spec/` text and conformance
  cases (D-ECO-1) before merge.
- **Q-ECO-2** (Closed 2026-12-20 by D-ECO-5) 1.0 is the first release
  that promises long-term source compatibility.
- **Q-ECO-3** (Closed 2026-12-20 by D-CMP-8, D-ECO-1) OCaml stays as the
  reference implementation through 1.0; the spec defines the contract for
  a second implementation.
- **Q-ECO-4** (Closed 2026-12-20 by D-ECO-9) Publish a root SECURITY.md
  pointing to a private reporting channel; security and soundness fixes
  ship as patch releases with machine-readable advisories.
- **Q-ECO-5** (Closed 2026-12-20 by D-ECO-9) The "VA" name and official
  logo are reserved for unmodified official toolchain releases; forks,
  packages, and educational content may reference VA with attribution.
  Formal registration deferred until approaching 1.0.

## Cross-references

- Decisions process: [the index](README.md).
- Diagnostics codes: [15 Diagnostics](15-diagnostics.md).
- Package versioning: [08 Modules](08-modules-and-packages.md).
- Undefined behavior list: [16 Safety](16-safety.md).
