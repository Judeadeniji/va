Gate 2 package model: manifest entry/bin, aliases, staged warnings.

  $ mkdir -p lib app
  $ printf 'name = "p"\nentry = "lib.va"\n' > lib/va.toml
  $ printf 'pub fn answer(): i32 { return 42 }\n' > lib/lib.va
  $ printf 'name = "app"\nentry = "lib.va"\nbin = "main.va"\n[dependencies]\nfirst = { path = "../lib" }\n' > app/va.toml
  $ printf 'pub fn x(): i32 { return 1 }\n' > app/lib.va
  $ cat > app/main.va <<'EOF'
  > const first = @import("first")
  > fn main(): i32 { return first.answer() }
  > EOF
  $ (cd app && ../../../src/main.exe run); echo exit=$?
  exit=42
  $ (cd app && ../../../src/main.exe package --json) | grep -o '"library_only":false'
  "library_only":false
  $ printf 'name = "x"\nentri = "lib.va"\nx-editor = "y"\n' > app/va.toml
  $ (cd app && ../../../src/main.exe check main.va 2>&1 | head -1)
  warning[W0202]: unknown key `entri` in va.toml; did you mean `entry`?. It is ignored; extension keys start with `x-`
  $ printf 'name = "x"\n[package]\nentry = "lib.va"\n' > app/va.toml
  $ (cd app && ../../../src/main.exe check --fix va.toml && cat va.toml)
  applied manifest fixes in va.toml
  name = "x"
  entry = "lib.va"
  [package]
  $ printf 'name = "app"\n[dependencies]\nfirst = { path = "../lib" }\n' > app/va.toml
  $ cat > app/main.va <<'EOF'
  > const first = @import("first/lib")
  > fn main(): i32 { return first.answer() }
  > EOF
  $ (cd app && ../../../src/main.exe run 2>&1 | grep -c "reaches inside dependency"); echo done
  1
  done
