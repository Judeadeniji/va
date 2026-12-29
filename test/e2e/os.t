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
  arg world
  env hello
  unset missing
  $ VA_TEST_VALUE=$(printf '\377') ./prog "$(printf '\376')"
  arg invalid
  env invalid
  unset missing
