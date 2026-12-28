#!/bin/sh
# Enforce the code organization rules in AGENTS.md section 3.
# Usage: tools/check_organization.sh [repo-root]

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=${1:-$(CDPATH= cd -- "$here/.." && pwd)}
cd "$root" || {
  echo "organization: cannot enter $root" >&2
  exit 2
}

failures=0
fail() {
  printf 'organization: %s\n' "$*" >&2
  failures=$((failures + 1))
}

# 1. No .ml/.mli file may exceed 600 lines (AGENTS.md section 3.3).
for dir in src test tools; do
  [ -d "$dir" ] || continue
  for f in $(find "$dir" -type f \( -name '*.ml' -o -name '*.mli' \) | sort); do
    lines=$(awk 'END { print NR }' "$f")
    if [ "$lines" -gt 600 ]; then
      fail "$f has $lines lines (limit 600)"
    fi
  done
done

# 2. Every library module ships an explicit interface; src/main.ml is the thin
#    executable wrapper, and inline test modules under test/ are excluded.
for f in $(find src test/harness -type f -name '*.ml' | sort); do
  [ "$f" = "src/main.ml" ] && continue
  [ -f "${f%.ml}.mli" ] ||
    fail "$f is missing sibling interface ${f%.ml}.mli"
done

# 3. Library layers, facades, helper naming, and dependency DAG.
allowed_deps() {
  case "$1" in
    base) echo "" ;;
    syntax) echo "va.base" ;;
    hir) echo "va.syntax" ;;
    mir) echo "va.hir" ;;
    codegen) echo "va.mir" ;;
    driver) echo "va.codegen cmdliner unix" ;;
    *) return 1 ;;
  esac
}

if [ -f src/dune ]; then
  main_libs=$(tr '\n' ' ' < src/dune |
    sed -n 's/.*(libraries[[:space:]]*\([^)]*\)).*/\1/p')
  if [ "$main_libs" != "va.driver" ]; then
    fail "src/dune: src/main.ml must depend only on va.driver (found: ${main_libs:-none})"
  fi
else
  fail "src/dune is missing"
fi

for d in src/*; do
  [ -d "$d" ] || continue
  lib=${d#src/}
  dune="$d/dune"
  if [ ! -f "$dune" ]; then
    fail "$d is missing a dune file"
    continue
  fi

  if ! allowed=$(allowed_deps "$lib"); then
    fail "$d is not a recognized compiler layer (base, syntax, hir, mir, codegen, driver)"
    continue
  fi

  grep -q "(name va_$lib)" "$dune" ||
    fail "$dune: expected library name va_$lib"
  grep -q "(public_name va.$lib)" "$dune" ||
    fail "$dune: expected public_name va.$lib"
  [ -f "$d/va_$lib.ml" ] ||
    fail "$d is missing facade va_$lib.ml"
  [ -f "$d/va_$lib.mli" ] ||
    fail "$d is missing facade interface va_$lib.mli"

  if [ -n "$(find "$d" -mindepth 2 -name '*.ml' -print -quit)" ]; then
    grep -q "(include_subdirs unqualified)" "$dune" ||
      fail "$dune: subdirectories require (include_subdirs unqualified)"
  fi

  for sub in $(find "$d" -mindepth 1 -maxdepth 1 -type d | sort); do
    component=${sub##*/}
    for f in $(find "$sub" -type f \( -name '*.ml' -o -name '*.mli' \) | sort); do
      base=${f##*/}
      case "$base" in
        "$component.ml" | "$component.mli" | "$component"_*) ;;
        *)
          fail "$f: helpers under $component/ must be $component.ml/.mli or ${component}_*.ml/.mli"
          ;;
      esac
    done
  done

  libs=$(tr '\n' ' ' < "$dune" |
    sed -n 's/.*(libraries[[:space:]]*\([^)]*\)).*/\1/p')
  for dep in $libs; do
    case " $allowed " in
      *" $dep "*) ;;
      *)
        fail "$dune: dependency '$dep' is not allowed for va.$lib (allowed: ${allowed:-none})"
        ;;
    esac
  done
done

# 4. Pure compiler layers have zero I/O, no process exit, and no top-level
#    mutable globals. Only driver and src/main.ml may touch the outside world.
code_filter="$root/tools/ocaml_code.awk"
forbidden='(^|[^A-Za-z0-9_])(Unix|Sys)\.[A-Za-z_]|(^|[^A-Za-z0-9_])(open_in|open_out|open_process|open_temp_file)([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])(In_channel|Out_channel|Filename)\.|(^|[^A-Za-z0-9_])(print_endline|print_string|print_int|print_float|print_char|prerr_endline|prerr_string|prerr_int|prerr_char)([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])(Printf|Format)\.(printf|eprintf|fprintf|print)|(^|[^A-Za-z0-9_])exit([^A-Za-z0-9_]|$)'
globals='^[0-9]+:(let|and)[[:space:]]+[a-z_][A-Za-z0-9_]*([[:space:]]*:.*)?[[:space:]]*=[[:space:]]*(ref|Hashtbl\.create)([^A-Za-z0-9_]|$)'

for d in src/base src/syntax src/hir src/mir src/codegen; do
  [ -d "$d" ] || continue
  for f in $(find "$d" -type f \( -name '*.ml' -o -name '*.mli' \) | sort); do
    if hit=$(awk -f "$code_filter" "$f" | grep -E "$forbidden" | head -n 1) &&
      [ -n "$hit" ]; then
      fail "$f: forbidden side effect or process call in pure layer ($hit)"
    fi
    if hit=$(awk -f "$code_filter" "$f" | grep -E "$globals" | head -n 1) &&
      [ -n "$hit" ]; then
      fail "$f: top-level mutable global in pure layer ($hit)"
    fi
  done
done

# 5. All OCaml sources are ocamlformat-clean at the version pinned in .ocamlformat.
if ! command -v ocamlformat >/dev/null 2>&1; then
  fail "ocamlformat not found on PATH (expected per the .ocamlformat version pin)"
else
  for f in $(find src test tools -type f \( -name '*.ml' -o -name '*.mli' \) | sort); do
    if ! out=$(ocamlformat --check "$f" 2>&1); then
      fail "$f is not ocamlformat-clean (fix with: ocamlformat --inplace $f)"
      printf '%s\n' "$out" >&2
    fi
  done
fi

if [ "$failures" -ne 0 ]; then
  printf 'organization: %d violation(s); see AGENTS.md section 3\n' "$failures" >&2
  exit 1
fi

sh tools/check_diagnostic_registry.sh >/dev/null || exit 1
python3 tools/check_diagnostic_messages.py || exit 1
echo "organization: ok"
