# tree-sitter-va

The official [tree-sitter](https://tree-sitter.github.io/tree-sitter/)
grammar for the VA programming language. It powers syntax
highlighting, folding, indentation, and structural selection in
editors that use tree-sitter. It is not the compiler frontend: the
language server (`va lsp`) reuses the compiler's own lexer, parser,
and type checker, so diagnostics and hover types match `va check`
exactly. This grammar only has to highlight and fold well.

The grammar is maintained from the normative EBNF in
`grammar/va.ebnf` at the repository root and checked against the
compiler parser. It is versioned independently under SemVer: minor
bumps for additive syntax, major bumps only when an edition-level
syntax change alters the grammar. It is licensed under MIT, like
the reference VS Code extension.

## Using it

Point your editor's tree-sitter support at this directory. The
grammar name is `va`, the scope is `source.va`, and it applies to
`.va` files. Queries live in `queries/`:

- `highlights.scm`: syntax highlighting. The `enum` keyword, the
  `error` qualifier in `enum(error) IoError`, and the type name are
  three separate captures, and intrinsics such as `@size_of` are
  distinct from ordinary calls.
- `locals.scm`: scopes, definitions, and references.
- `folds.scm`, `indents.scm`, `textobjects.scm`: folding,
  indentation, and structural selection.
- `injections.scm`: doc comments inject Markdown.

## Generated parser

The generated parser (`src/parser.c`, about 14 MB, plus
`src/grammar.json` and `src/node-types.json`) is not committed. It
is large, it changes wholesale on every grammar edit, and this
repository is pushed through a connector that cannot carry it
comfortably. The handwritten external scanner (`src/scanner.c`) is
committed, since it is source, not output.

Regenerate before use:

```sh
cd editors/tree-sitter-va
npm install
npm run generate
npm test
```

`npm install` fetches the pinned `tree-sitter-cli` from
`devDependencies`. If you already have a `tree-sitter` binary,
`tree-sitter generate` and `tree-sitter test` do the same job.
Most editors that build grammars from source run the generate step
for you; if yours does not, run it once after cloning.

## Verifying a grammar change

```sh
tree-sitter generate
tree-sitter test
tree-sitter parse ../../stdlib/*/index.va ../vscode/examples/example.va
```

The corpus tests in `test/corpus/` cover declarations, enums and
error enums, types, expressions, switch patterns, and control
flow. Every standard library file and the VS Code example must
parse with no `ERROR` nodes. Book examples in `docs/book/` marked
with a `va` fence must parse too, except the ones the book shows as
invalid programs with their diagnostics.

## Design notes

VA statements end at newlines, so the external scanner emits a
statement terminator token at a newline whenever the grammar can
accept one, the same trick the Go grammar uses for semicolon
insertion. The scanner also handles nested block comments and
string content, so a comment opener inside a string is never
mistaken for a comment.

Types and switch patterns share the expression grammar: a union
type is a binary `|` expression in `return_type` position, an
optional type is a prefix `?`, an applied type is a call, and a
variant pattern is a field expression. Separate type and pattern
grammars that overlap expressions everywhere make the parser state
count explode. Node fields still say which role an expression
plays, so queries tell types from values by position. Type,
pattern, and header positions use restricted expression forms that
cannot absorb a following body block, which is what keeps
`fn f(): Backdrop { ... }` and `if n > buf.len { ... }` reading
the brace as a body.

Known limits, all highlighting-only:

- A bare imported block argument, `scope { ... }`, reads as a name
  statement followed by a block. The qualified form,
  `thread.scope { ... }`, is a block argument node.
- A record literal as an `if` condition operand, as in
  `if p == Point { x: 1 } { ... }`, does not parse. Parenthesise
  it.
- The grammar is lenient where the compiler is strict, and strict
  nowhere the compiler is lenient by design. Diagnostics belong to
  `va check` and `va lsp`.

## Bindings

`bindings/c/` carries the C header and the `Makefile` builds a
static or shared library once the parser is generated.
`bindings/node/` and `binding.gyp` are the standard Node binding
scaffolding; the native build has not been verified in this
repository's environment, so treat it as scaffolding to verify
before publishing to npm.
