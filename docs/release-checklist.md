# Release checklist

What must be true before a VA release is announced. Every item is
checked against evidence, not memory: a command output, a test run,
or a file in the tree.

## Verification

- [ ] `dune build -j1` clean.
- [ ] `dune runtest -j1 --force` green, organization check included.
- [ ] Whole-book check green:
      `python3 tools/check_book_examples.py "$(pwd)/_build/default/src/main.exe"`.
- [ ] Book describes the compiler as it behaves today: no status
      note for a limitation that was fixed, no claim the compiler
      does not back. Safety wording exact: the no-UB promise is not
      claimed until it is verified met.
- [ ] `va new` scaffold runs: create, `va run`, `va test`,
      `va package --json` shows the expected entry and bin.
- [ ] Path dependency round trip: `va add`, import, `va.lock`
      committed, stale lockfile refused.
- [ ] `va publish --dry-run` file list matches the package contents;
      publish to a local registry and resolve it back as a version
      dependency through `VA_REGISTRY`.

## Honesty gates

- [ ] Known issues current: `docs/known-issues.md` lists every
      unverified target, unimplemented surface, and rough edge the
      release notes would otherwise imply away. Listing a target is
      not claiming it runs there.
- [ ] No hosted registry claim: path, git, tarball, local registry,
      and self-hosted registry are the supported routes until an
      official registry exists.
- [ ] Install channels named in any announcement actually work from
      a clean machine. A channel that does not exist yet is not
      announced.
- [ ] Version strings agree: `va version`, manifest examples, and
      the release tag name the same version.
- [ ] Migration notes current: `docs/package-migration.md` covers
      every form deprecated or removed since the last release, with
      the boundary version where warnings become errors.

## Mechanics

- [ ] Commits are separate logical changes, pushed, and the remote
      head verified against the local tree. Remote commit count
      counted on the remote, not from the local range.
- [ ] Editor extension rebuilt at its current version unless a bump
      was explicitly decided; grammar and LSP match the compiler.
- [ ] Release notes drafted from the actual commits, plain list of
      changes, no claim without a test or a probe behind it.
