# Diagnostics

VA errors say what is wrong and how to fix it, in plain language. You do not
need to know the design documents to understand an error.

A diagnostic has a severity, a code, a location with a snippet and caret,
and often a hint with concrete code:

```
error[E0307]: You cannot assign to this. Only `var` bindings, fields of
mutable values, and elements of mutable slices can be assigned to.
```

That shape is illustrative; run `va explain E0307` for the full text of any
code:

```sh
va explain E0307
```

Habits that help:

- Read the first error first. VA avoids cascades: one unknown name produces
  one diagnostic, not a pile of follow-on errors.
- The hint usually contains the corrected spelling. `let` suggests `const`
  or `var`. Bare assignment to an undeclared name suggests declaring it.
  `const _ =` suggests `_ =`.
- `--message-format json` gives machine-readable diagnostics for editors and
  agents.
- `--error-limit N` caps how many errors print (default 20, 0 means all).
- `-Werror` turns warnings into errors; `-Wno-unused` silences one warning
  class.

Color is restrained: severity and caret colored, body default, notes muted.
Turn it off with `--color off` or `NO_COLOR=1`.
