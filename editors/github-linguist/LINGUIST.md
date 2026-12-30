# GitHub Linguist submission checklist for VA

Goal: `.va` files and `va` code fences highlighted on GitHub, VA in
language statistics and code search. All of that comes from one place:
[github-linguist/linguist](https://github.com/github-linguist/linguist).
There is no separate registration. Once a language is merged into
Linguist and a Linguist release reaches GitHub, detection, highlighting,
the language bar, code search filtering, and Markdown fence highlighting
by language name or alias follow automatically. Expect weeks to a few
months between merge and visible effect, because Linguist releases are
cut by GitHub staff and deployed as a production dependency.

## Requirements, verified 2026-12-30 against Linguist CONTRIBUTING.md

- [x] TextMate grammar with a stable scope name (`source.va`), in a
  repository with an approved license (MIT). Linguist vendors grammars as
  git submodules under `vendor/grammars`, added with
  `script/add-grammar <url>`. The grammar repo must be standalone.
  This directory is that package, ready to split into its own repository
  (conventionally `language-va` or `va-tmLanguage`) when submission time
  comes. A VS Code extension repository is also accepted as the grammar
  source.
- [x] Real-world samples, not hello world, not so large they do not fit
  in a diff view. `samples/VA/` holds three standard library files
  (fmt, string, math), MIT licensed, originals in the VA repository.
- [x] Extension status: `.va` is not claimed by any language in
  `lib/linguist/languages.yml` today, so no heuristics entry is needed
  to disambiguate. Note that most `.va` files currently on GitHub are
  Verilog-A analog models (about 6960 files at last count). If VA is
  added, Linguist will classify those as VA unless a heuristic separates
  them, so expect maintainers to ask for one. A heuristic sketch is
  below.
- [ ] Usage: at least 2000 files with the extension indexed in the last
  year, excluding forks, with a reasonable distribution across unique
  `user/repo` combinations. The language owner's own repositories are
  filtered out of the assessment. This is the blocker.

## Usage evidence, measured 2026-12-30

Method: GitHub code search through the API.

- `extension:va user:Judeadeniji -is:fork`: 108 files, all in
  `Judeadeniji/va`.
- `extension:va "enum(error)" -is:fork`: 11 files, all in
  `Judeadeniji/va`.
- `extension:va "@import" -user:Judeadeniji -is:fork`: 0 files.
- `extension:va comptime -user:Judeadeniji -is:fork`: 0 files.

So VA usage outside the owner's repository is effectively zero today,
against a bar of 2000 files across many repositories. Opening a
Linguist PR now would get it closed as a new or hobby language; the
contributing guide says so explicitly. Do not open it yet.

What counts toward eligibility: public repositories, not forks, written
by people other than the language owner, containing real `.va` files,
indexed within the last year. There is no shortcut: adoption first,
then submission. Young languages that made it (Zig, Odin, V) all crossed
the usage bar before or alongside submission.

## The languages.yml entry, ready to paste

Name: `VA`. The stylized form V∆ cannot be a Linguist name; `VA` matches
the grammar name and the extension. The lowercase alias `va` is implicit
from the name, which is what makes `va` code fences work.

```yaml
VA:
  type: programming
  color: "#f0a832"
  extensions:
  - ".va"
  tm_scope: source.va
  ace_mode: text
```

Color `#f0a832` is the amber of the VA delta mark in the editor icon.
`ace_mode: text` because there is no Ace mode for VA; several languages
ship that way. Omit `language_id`; generate it with
`script/update-ids` in the Linguist checkout.

## Heuristic sketch, if maintainers ask

Verilog-A files contain `module`, `endmodule`, `analog`, `electrical`,
or backtick directives such as `` `include ``. VA files contain
`@import(`, `fn `, `comptime`, or `enum(error)`. A `heuristics.yml`
rule for `.va` matching VA markers first, then Verilog-A markers, with
the classifier as fallback, would keep false positives near zero. At
least two samples per language are required if a heuristic is added;
collect Verilog-A samples from their original repositories with license
noted at submission time.

## PR description draft, for when usage qualifies

Title: Add VA language support

- New language VA, extension `.va`, scope `source.va`.
- Grammar: link to the standalone grammar repository (MIT).
- Samples: `samples/VA/fmt.va`, `string.va`, `math.va`, real standard
  library code from github.com/Judeadeniji/va, MIT licensed.
- Usage: link GitHub code search results showing in-the-wild `.va`
  files excluding forks and excluding the language owner, with counts.
- Note the Verilog-A overlap on `.va` and the heuristic included to
  separate them.

Fill the Linguist PR template completely; unfilled templates are not
reviewed.

## Interim state

Until VA is in Linguist, `.va` files on GitHub render as plain text and
`va` code fences are unhighlighted. There is no honest `.gitattributes`
shortcut: `linguist-language=VA` does nothing while VA is unknown to
Linguist, and mapping `.va` to a similar language would misclassify the
files and pollute that language's statistics. Browser extensions that
highlight unknown languages locally exist as a personal stopgap only.

Adjacent surfaces, separate from Linguist: the tree-sitter grammar in
`editors/tree-sitter-va/` can be submitted to nvim-treesitter and the
tree-sitter registry independently of GitHub usage; highlight.js,
Rouge, and Pygments each take their own grammar contributions and are
optional follow-ups.
