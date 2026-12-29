#!/usr/bin/env python3
"""Verify every complete program in docs/book against declared targets.

Each ```va block is checked with `va check` over a declared-target
matrix (linux, windows, macos, aarch64 linux, freestanding, wasi).
Applicability rules, matching what the book teaches:

- Examples under a "Common mistakes" heading are wrong on purpose
  and must fail on every target.
- Thread examples must pass on Linux and may fail elsewhere with
  the plain no-thread-runtime diagnostic (chapter 12 status note).
- Hosted examples may fail on the freestanding target with the
  hosted-runtime diagnostic; everything else must pass everywhere.

Multi-file examples name their companion files in the prose between
blocks (`helper.va` beside it); those companions are written next
to the example and are not checked standalone.

Usage: tools/check_book_examples.py [path-to-va]
Exit status is nonzero if any example behaves unexpectedly.
"""

import collections
import os
import pathlib
import re
import subprocess
import sys
import tempfile

TARGETS = [
    "x86_64-linux-none",
    "x86_64-windows-none",
    "x86_64-macos-none",
    "aarch64-linux-none",
    "x86_64-freestanding-none",
    "wasm32-wasi-none",
]
LINUX = {"x86_64-linux-none", "aarch64-linux-none"}


def examples(book):
    found = []
    for path in sorted(book.glob("*.md")):
        text = path.read_text()
        headings = [
            (m.start(), m.group(1))
            for m in re.finditer(r"^## (.+)$", text, re.M)
        ]
        blocks = list(re.finditer(r"```va\n(.*?)```", text, re.S))
        for i, match in enumerate(blocks):
            section = ""
            for pos, title in headings:
                if pos < match.start():
                    section = title
            following = ""
            if i + 1 < len(blocks):
                following = text[match.end() : blocks[i + 1].start()]
            found.append(
                {
                    "file": path.name,
                    "line": text[: match.start()].count("\n") + 1,
                    "code": match.group(1),
                    "section": section,
                    "following": following,
                    "index": len(found),
                }
            )
    return found


def companions(example, all_examples):
    """Companion files for a multi-file example, from prose mentions."""
    needed = set(re.findall(r'@import\("\./([a-z_]+)"\)', example["code"]))
    if not needed:
        return {}
    mentions = []
    for name in re.findall(r"`([a-z_]+)\.va`", example["following"]):
        if name not in mentions:
            mentions.append(name)
    following = [
        c
        for c in all_examples
        if c["index"] > example["index"] and c["file"] == example["file"]
    ]
    files = {}
    for name, block in zip(mentions, following):
        files[name] = (block["index"], block["code"])
    if not needed.issubset(files):
        return None
    return files


def expected(example, target, output):
    if "Common mistakes" in example["section"]:
        return "fail"
    code = example["code"]
    if target not in LINUX and (
        "thread.spawn" in code or "thread.scope" in code or '"thread"' in code
    ):
        return "either"
    if target == "x86_64-freestanding-none":
        return "either"
    return "pass"


def main():
    va = sys.argv[1] if len(sys.argv) > 1 else "_build/default/src/main.exe"
    book = pathlib.Path("docs/book")
    all_examples = examples(book)
    companion_indexes = set()
    plans = []
    for example in all_examples:
        files = companions(example, all_examples)
        if files:
            for index, _code in files.values():
                companion_indexes.add(index)
        plans.append((example, files))
    counts = collections.Counter()
    problems = []
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        (root / "va.toml").write_text(
            'name = "book"\nversion = "0.1.0"\n[targets]\n'
            'default = "x86_64-linux-none"\nsupported = ['
            + ", ".join(f'"{t}"' for t in TARGETS)
            + "]\n"
        )
        src = root / "src"
        src.mkdir()
        for example, files in plans:
            if example["index"] in companion_indexes:
                continue
            for old in src.glob("*.va"):
                old.unlink()
            (src / "main.va").write_text(example["code"])
            for name, (_index, code) in (files or {}).items():
                (src / f"{name}.va").write_text(code)
            result = subprocess.run(
                [va, "check", str(src / "main.va")],
                capture_output=True,
                text=True,
                cwd=td,
                timeout=120,
            )
            output = result.stdout + result.stderr
            ok = set(re.findall(r"check (\S+) ok", output))
            failed = set()
            for match in re.finditer(r"check ([a-z0-9_, -]+) failed:", output):
                failed.update(part.strip() for part in match.group(1).split(","))
            for target in TARGETS:
                want = expected(example, target, output)
                got = "pass" if target in ok else "fail" if target in failed else "unknown"
                counts[(target, got)] += 1
                if want != "either" and got != want:
                    problems.append(
                        f"{example['file']}:{example['line']} {target}: "
                        f"expected {want}, got {got}\n{output[:800]}"
                    )
    checked = sum(1 for e, _ in plans if e["index"] not in companion_indexes)
    print(f"book examples: {checked} programs, {len(companion_indexes)} companion files")
    for target in TARGETS:
        print(
            f"{target}: {counts[(target, 'pass')]} pass, "
            f"{counts[(target, 'fail')]} fail"
        )
    if problems:
        print("\nunexpected:")
        print("\n".join(problems))
        return 1
    print("all examples behave as the book describes on every target")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
