Tuple members keep their exact types: an optional member is not
unwrapped, an error-union member is not unwrapped, and a const bound
to a call returning such a tuple materializes without turning null
or an error variant into a struct literal.

  $ cat > opt_tuple.va <<'EOF'
  > fn take(x: i32): i32 { return x }
  > fn make(): [?i32, str] {
  >     const x: ?i32 = null
  >     return [x, "hi"]
  > }
  > fn main(): i32 {
  >     const ot = make()
  >     return take(ot.0)
  > }
  > EOF
  $ ../../src/main.exe check opt_tuple.va 2>&1 | grep -c "expected i32, found ?i32"; ../../src/main.exe check opt_tuple.va 2>/dev/null; echo exit=$?
  1
  exit=1

  $ cat > err_tuple.va <<'EOF'
  > enum(error) E { Bad }
  > fn take(x: i32): i32 { return x }
  > fn make(): [i32 | E, str] { return [E.Bad, "hi"] }
  > fn main(): i32 {
  >     const ot = make()
  >     return take(ot.0)
  > }
  > EOF
  $ ../../src/main.exe check err_tuple.va 2>&1 | grep -c "unknown struct"; ../../src/main.exe check err_tuple.va 2>&1 | grep -c "found (i32 | E)"; ../../src/main.exe check err_tuple.va 2>/dev/null; echo exit=$?
  0
  1
  exit=1

  $ cat > ok_tuple.va <<'EOF'
  > enum(error) ParseError { Empty, Bad }
  > fn make(): [?i32, ParseError] {
  >     const x: ?i32 = null
  >     return [x, ParseError.Empty]
  > }
  > fn main(): i32 {
  >     const t = make()
  >     if t.0 != null { return 1 }
  >     if t.1 != ParseError.Empty { return 2 }
  >     return 42
  > }
  > EOF
  $ ../../src/main.exe run ok_tuple.va; echo exit=$?
  exit=42

Must-consume diagnostics name tuple types with commas, in VA syntax:

  $ cat > consume_tuple.va <<'EOF'
  > const thread = @import("thread")
  > fn work(): i32 { return 1 }
  > fn main(): i32 {
  >     const pair = [thread.spawn(work), 1]
  >     return pair.1
  > }
  > EOF
  $ ../../src/main.exe check consume_tuple.va 2>&1 | grep -c "\[thread.JoinHandle(i32), i32\]"; ../../src/main.exe check consume_tuple.va 2>/dev/null; echo exit=$?
  1
  exit=1
