# Strip OCaml comments and blank string/character literals so shell hygiene
# checks only match code. Emits "LINENO:CODE" per source line, preserving line
# numbers. Handles nested (* ... *) comments and escaped literals.

BEGIN {
  depth = 0
  in_str = 0
  esc = 0
}

{
  line = $0
  n = length(line)
  out = ""
  i = 1
  while (i <= n) {
    c = substr(line, i, 1)
    d = (i < n) ? substr(line, i + 1, 1) : ""

    if (depth > 0) {
      if (c == "(" && d == "*") { depth++; i += 2; continue }
      if (c == "*" && d == ")") { depth--; i += 2; continue }
      i++
      continue
    }

    if (in_str) {
      if (esc) { esc = 0 }
      else if (c == "\\") { esc = 1 }
      else if (c == "\"") { in_str = 0 }
      i++
      continue
    }

    if (c == "(" && d == "*") { depth++; i += 2; continue }
    if (c == "\"") { in_str = 1; i++; continue }

    # A single quote starts a character literal only when it closes shortly
    # after; otherwise it is an identifier prime (e.g. [x']).
    if (c == "'" && i < n) {
      j = i + 1
      closed = 0
      cj = substr(line, j, 1)
      if (cj == "\\") {
        j += 2
        if (j <= n && substr(line, j, 1) == "'") closed = 1
      } else if (j <= n) {
        j++
        if (j <= n && substr(line, j, 1) == "'") closed = 1
      }
      if (closed) { i = j + 1; continue }
    }

    out = out c
    i++
  }
  printf "%d:%s\n", NR, out
}
