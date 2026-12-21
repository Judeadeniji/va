# V∆

**VA** — a programming language, currently at the design stage. The name is stylized **V∆** in display text; the CLI and identifiers use `va`.

The compiler is an OCaml project. The language itself does not exist yet; the
design lives in [`docs/`](docs/README.md), one working document per area, with
numbered decisions and open questions. Start at
[`docs/00-vision.md`](docs/00-vision.md).

## Build & Run

To build and run the project:

```sh
dune build
./_build/default/main.exe
```

Or run directly:

```sh
dune exec main
```

## Governance & Security

- [`GOVERNANCE.md`](GOVERNANCE.md) — how VA decisions are proposed, ratified, and recorded during `0.x`.
- [`SECURITY.md`](SECURITY.md) — how to report vulnerabilities privately.

## License

MIT License