os.arg, os.env, and os.cwd validate platform bytes as UTF-8
instead of forging a str: invalid bytes are OsError.InvalidUtf8,
distinct from unset or out of range (OsError.NotFound).

  $ cat > main.va <<'EOF'
  > const os = @import("os")
  > const fmt = @import("fmt")
  > fn show(label: str, value: str | os.OsError): void | error {
  >     if @is_error(value) {
  >         if value == os.OsError.InvalidUtf8 {
  >             fmt.println("{} invalid", [label])?
  >             return
  >         }
  >         fmt.println("{} missing", [label])?
  >         return
  >     }
  >     fmt.println("{} {}", [label, value])?
  >     return
  > }
  > fn main(): void | error {
  >     show("arg", os.arg(1))?
  >     show("env", os.env("VA_TEST_VALUE"))?
  >     show("unset", os.env("VA_DEFINITELY_UNSET_VAR_12345"))?
  >     return
  > }
  > EOF
  $ ../../src/main.exe build main.va -o prog && VA_TEST_VALUE=hello ./prog world
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> main.va:13:5
     |
  13 |     return
     |     ^^^^^^
  warning[W0019]: this `return` is the last statement of a function that returns success or an error; falling off the end already returns success, so it does nothing; remove it
     --> main.va:19:5
     |
  19 |     return
     |     ^^^^^^
  arg world
  env hello
  unset missing
  $ VA_TEST_VALUE=$(printf '\377') ./prog "$(printf '\376')"
  arg invalid
  env invalid
  unset missing

Short entries before the sought name, and names that are only a
prefix of an entry (or have the entry as a prefix), must not match
or read past the entry.

  $ env -i A=1 B=2 VA_TEST_VALUE=hello ./prog world
  arg world
  env hello
  unset missing
  $ env -i A=1 VA_TEST_VALUE_EXTRA=nope VA_TEST_VAL=nope ./prog world
  arg world
  env missing
  unset missing
