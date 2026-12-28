#!/usr/bin/env python3
"""Fail if an internal design-decision ID appears in a user-facing string.

Decision IDs (for example D-SYN-10) belong in comments and design docs,
never in diagnostics, help text, explain entries, or panic messages.
"""
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src")
PATTERN = re.compile(r"D-[A-Z]+(-[0-9]+)?|ADR ?[0-9]+")


def string_literals(text):
    i, n = 0, len(text)
    while i < n:
        if text.startswith("(*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if text.startswith("(*", i):
                    depth, i = depth + 1, i + 2
                elif text.startswith("*)", i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
            continue
        m = re.match(r"\{([a-z_]*)\|", text[i:])
        if m:
            end = "|" + m.group(1) + "}"
            j = text.find(end, i)
            if j >= 0:
                yield text[i + m.end():j]
                i = j + len(end)
                continue
        if text[i] == "'" and i + 2 < n and text[i + 2] == "'":
            i += 3
            continue
        if text.startswith("'\\", i):
            j = text.find("'", i + 2)
            if 0 < j - i <= 6:
                i = j + 1
                continue
        if text[i] == '"':
            j = i + 1
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == '"':
                    break
                j += 1
            yield text[i + 1:j]
            i = j + 1
            continue
        i += 1


def main():
    failures = []
    for dirpath, _, files in os.walk(ROOT):
        for name in sorted(files):
            if not name.endswith(".ml"):
                continue
            path = os.path.join(dirpath, name)
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
            for lit in string_literals(text):
                if PATTERN.search(lit):
                    failures.append(f"{path}: decision ID in message: {lit!r}")
    for failure in failures:
        print(failure, file=sys.stderr)
    if failures:
        print(
            "diagnostic messages must not mention internal design decisions; "
            "explain the problem and the fix in plain language",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
