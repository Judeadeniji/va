# VA TextMate grammar

Syntax highlighting grammar for the VA programming language (stylized V∆),
in TextMate format with scope name `source.va`.

This package is the standalone form of the grammar that ships in the VA
VS Code extension (`editors/vscode/syntaxes/va.tmLanguage.json` in the
[VA repository](https://github.com/Judeadeniji/va)). It exists so the
grammar can live in its own repository, which is what GitHub Linguist
requires before it will vendor a grammar for highlighting `.va` files and
`va` code fences on GitHub.

## Contents

- `grammars/va.tmLanguage.json`: the grammar. It has no editor-specific
  dependencies and works in any TextMate-compatible highlighter.
- `samples/VA/`: real VA source files from the VA standard library, used
  as Linguist samples. They are MIT licensed, like the rest of VA.
- `LINGUIST.md`: the submission checklist, the exact `languages.yml`
  entry, and the current usage evidence.

## Status

VA is not in GitHub Linguist yet. Linguist only adds a language once its
extension has at least 2000 files indexed on GitHub in the last year,
excluding forks, spread across many repositories, with the language
owner's own repositories filtered out of the assessment. VA does not meet
that bar yet, so `.va` files on GitHub currently render without VA
highlighting. See `LINGUIST.md` for the numbers and the path to
eligibility.

## License

MIT. See `LICENSE`.
