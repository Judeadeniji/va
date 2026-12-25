Phase 0 walking skeleton: `va build` produces a native binary whose `main`
returns 42, linked with no libc.

  $ ../../src/main.exe build
  $ ./a.out; echo "exit=$?"
  exit=42
  $ ../../src/main.exe run; echo "run_exit=$?"
  run_exit=42
  $ if command -v readelf >/dev/null 2>&1; then readelf -l ./a.out | grep -q INTERP || echo "no libc: yes"; fi
  no libc: yes
