#!/bin/sh
# Frozen diagnostic registry (user ruling 2026-12-28): every emitted code
# must have an explain entry; new codes need a registry entry first.
set -eu
codes=$(grep -rhoE '"[EW][0-9]{4}"' src --include='*.ml' | tr -d '"' | sort -u)
reg=$(grep -oE '\("[EW][0-9]{4}"' src/base/diagnostic.ml | tr -d '("' | sort -u)
missing=$(printf '%s\n' "$codes" | grep -vxF -f - <<REG || true
$reg
REG
)
# grep -f with stdin above is unreliable; do it with comm instead.
tmp=$(mktemp -d)
printf '%s\n' "$codes" > "$tmp/codes"
printf '%s\n' "$reg" > "$tmp/reg"
missing=$(comm -23 "$tmp/codes" "$tmp/reg")
rm -rf "$tmp"
if [ -n "$missing" ]; then
  echo "diagnostic codes missing from frozen registry: $missing" >&2
  exit 1
fi
echo "diagnostic registry: ok ($(printf '%s\n' "$reg" | wc -l) codes)"
