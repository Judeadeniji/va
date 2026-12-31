Declared targets: va check type-checks every [targets] supported
triple sequentially, --target narrows and says so, dependency
target promises are validated, and unspecified dependencies are
noted and checked against the project targets.

  $ mkdir -p app/src dep
  $ printf 'name = "dep"\nversion = "0.1.0"\n' > dep/va.toml
  $ printf 'pub fn value(): i32 { return 1 }\n' > dep/lib.va
  $ cat > app/va.toml <<'EOF'
  > name = "app"
  > version = "0.1.0"
  > [dependencies]
  > dep = { path = "../dep" }
  > [targets]
  > default = "x86_64-linux-none"
  > supported = ["x86_64-linux-none", "x86_64-windows-none"]
  > EOF
  $ cat > app/src/main.va <<'EOF'
  > const builtin = @import("builtin")
  > const dep = @import("dep")
  > fn platform(): i32 {
  >     if builtin.os == builtin.Os.windows { return missing_windows() } else { return dep.value() }
  > }
  > fn main(): i32 { return platform() }
  > EOF

The Windows-only error is caught on this machine, and the
unspecified dependency is printed, not silently assumed:

  $ ../../src/main.exe check app/src/main.va 2>&1 | grep -E 'check .* ok|check .* failed|missing_windows|unspecified'; true
  note: dependency `dep` declares no supported targets (unspecified); checking it against the project targets
  check x86_64-linux-none ok
  4 |     if builtin.os == builtin.Os.windows { return missing_windows() } else { return dep.value() }
  check x86_64-windows-none failed:
  error[E0200]: `missing_windows` is not defined here. Check the spelling, or declare it before this point
  4 |     if builtin.os == builtin.Os.windows { return missing_windows() } else { return dep.value() }

Narrowing checks one target and names the ones skipped:

  $ ../../src/main.exe check --target x86_64-linux-none app/src/main.va 2>&1; echo $?
  note: check narrowed to x86_64-linux-none by --target; declared targets not checked: x86_64-windows-none
  note: dependency `dep` declares no supported targets (unspecified); checking it against the project targets
  warning[W0020]: the branch above always leaves, so this `else` is not needed; move its code after the `if` and drop the `else`
    --> app/src/main.va:4:75
    |
  4 |     if builtin.os == builtin.Os.windows { return missing_windows() } else { return dep.value() }
    |                                                                           ^^^^^^^^^^^^^^^^^^^^^^
  0

Fixed code passes every declared target:

  $ sed -i 's/missing_windows()/2/' app/src/main.va
  $ ../../src/main.exe check app/src/main.va 2>/dev/null; echo $?
  check x86_64-linux-none ok
  check x86_64-windows-none ok
  0

A dependency that declares targets must cover the project targets:

  $ printf '[targets]\nsupported = ["x86_64-linux-none"]\n' >> dep/va.toml
  $ ../../src/main.exe check app/src/main.va 2>&1 | grep 'does not support'; true
  error: dependency `dep` does not support target `x86_64-windows-none`. It declares supported targets: x86_64-linux-none. Remove `x86_64-windows-none` from [targets] supported in va.toml, or make `dep` a target-specific dependency
  $ printf 'name = "dep"\nversion = "0.1.0"\n' > dep/va.toml

Opting out is printed on every run:

  $ printf 'check = "none"\n' >> app/va.toml
  $ ../../src/main.exe check app/src/main.va 2>&1 | grep 'not checked'; true
  note: declared targets not checked ([targets] check = "none"): x86_64-linux-none, x86_64-windows-none
  $ sed -i 's/check = "none"/check = "host"/' app/va.toml
  $ ../../src/main.exe check app/src/main.va 2>&1 | grep 'not checked'; true
  note: [targets] check = "host"; declared targets not checked: x86_64-windows-none
  $ sed -i '/check = "host"/d' app/va.toml

Supported entries must be full triples including the ABI:

  $ sed -i 's/"x86_64-windows-none"/"x86_64-windows"/' app/va.toml
  $ ../../src/main.exe check app/src/main.va 2>&1 | grep -c 'full target triple'; true
  1

The check profile splits load, typecheck, and MIR per target. MIR
stays in `va check` because the flow, escape, and must-consume
errors are found there, not in typechecking:

  $ sed -i 's/"x86_64-windows"/"x86_64-windows-none"/' app/va.toml
  $ VA_CHECK_PROFILE=1 ../../src/main.exe check app/src/main.va 2>&1 | grep -oE 'profile [a-z0-9_-]+ manifest [0-9.]+ms load [0-9.]+ms typecheck [0-9.]+ms mir [0-9.]+ms other [0-9.]+ms total [0-9.]+ms' | sed -E 's/[0-9]+\.[0-9]+ms/Nms/g'
  profile x86_64-linux-none manifest Nms load Nms typecheck Nms mir Nms other Nms total Nms
  profile x86_64-windows-none manifest Nms load Nms typecheck Nms mir Nms other Nms total Nms
