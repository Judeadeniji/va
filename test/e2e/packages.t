Package fixes: pre-1.0 caret versions, target-specific dependencies,
pub(package) boundaries, import escapes, SHA-256 lockfile hashes, and
pinned git/tarball dependencies.

Caret versions resolve against a local registry; the lockfile records
the resolved version and a SHA-256 tree hash:

  $ mkdir -p reg/lib/0.2.9/src reg/lib/0.3.0/src reg/lib/0.0.3/src
  $ mkdir -p reg/lib/0.0.4/src reg/lib/1.9.0/src reg/lib/2.0.0/src app/src
  $ for v in 0.2.9 0.3.0 0.0.3 0.0.4 1.9.0 2.0.0; do
  >   printf 'name = "lib"\nversion = "%s"\n' $v > reg/lib/$v/va.toml
  >   printf 'pub fn value(): i32 { return 1 }\n' > reg/lib/$v/src/lib.va
  > done
  $ printf 'const lib = @import("lib")\nfn main(): i32 { return lib.value() }\n' > app/src/main.va
  $ for req in '^0.2.3' '^0.0.3' '^1.2.3' '0.2.3'; do
  >   printf 'name = "app"\nversion = "0.1.0"\n[dependencies]\nlib = "%s"\n' "$req" > app/va.toml
  >   (cd app && VA_REGISTRY=$OLDPWD/reg ../../../src/main.exe update > /dev/null)
  >   echo "$req -> $(cut -d' ' -f2 app/va.lock | tail -1)"
  > done
  ^0.2.3 -> 0.2.9
  ^0.0.3 -> 0.0.3
  ^1.2.3 -> 1.9.0
  0.2.3 -> 0.2.9
  $ grep -cE 'sha256:[0-9a-f]{64}$' app/va.lock; true
  1

Target-specific dependencies are honored for the matching target,
ignored for other targets, and never silently dropped:

  $ mkdir -p dep/src app2/src
  $ printf 'name = "dep"\nversion = "0.1.0"\n' > dep/va.toml
  $ printf 'const inner = @import("inner.va")\npub(package) fn secret(): i32 { return 1 }\npub fn value(): i32 { return inner.helper() }\n' > dep/src/lib.va
  $ printf 'pub(package) fn helper(): i32 { return 41 }\n' > dep/src/inner.va
  $ printf 'const dep = @import("dep")\nconst util = @import("util.va")\nfn main(): i32 { return dep.value() + util.one() }\n' > app2/src/main.va
  $ printf 'pub(package) fn one(): i32 { return 1 }\n' > app2/src/util.va
  $ cat > app2/va.toml <<'EOF'
  > name = "app2"
  > version = "0.1.0"
  > [target.'cfg(os = "linux")'.dependencies]
  > dep = { path = "../dep" }
  > [target.'cfg(os = "windows")'.dependencies]
  > winonly = { path = "../does-not-exist" }
  > EOF
  $ ../../src/main.exe check app2/src/main.va 2>&1 | grep -c 'does not exist'; true
  1
  $ sed -i 's|../does-not-exist|../dep|' app2/va.toml
  $ ../../src/main.exe check app2/src/main.va; echo $?
  0
  $ printf '[target.%s.dependencies]\nx = { path = "../dep" }\n' "'cfg(frobnicate)'" >> app2/va.toml
  $ ../../src/main.exe check app2/src/main.va 2>&1 | grep -c 'unsupported target predicate'; true
  1
  $ sed -i '/frobnicate/d; /x = /d' app2/va.toml
  $ printf '[dev-dependencies]\ny = { path = "../dep" }\n' >> app2/va.toml
  $ ../../src/main.exe check app2/src/main.va 2>&1 | grep -c 'unsupported section \[dev-dependencies\]'; true
  1
  $ sed -i '/dev-dependencies/d; /y = /d' app2/va.toml

pub(package) members work inside their package and are rejected from
other packages; relative imports cannot leave the package root:

  $ printf 'const dep = @import("dep")\nfn main(): i32 { return dep.secret() }\n' > app2/src/main.va
  $ ../../src/main.exe check app2/src/main.va 2>&1 | grep -c 'pub(package).*only be used inside its own package'; true
  1
  $ printf 'pub fn value(): i32 { return 99 }\n' > outside.va
  $ printf 'const outside = @import("../../outside.va")\nfn main(): i32 { return outside.value() }\n' > app2/src/main.va
  $ ../../src/main.exe check app2/src/main.va 2>&1 | grep -c 'leaves the package'; true
  1
  $ printf 'const util = @import("../src/util.va")\nfn main(): i32 { return util.one() }\n' > app2/src/main.va
  $ ../../src/main.exe check app2/src/main.va; echo $?
  0

Git dependencies must pin a rev or tag; the lockfile records the
resolved commit and is verified on check:

  $ export GIT_CEILING_DIRECTORIES=$PWD
  $ mkdir -p gitlib/src app3/src
  $ printf 'name = "gitlib"\nversion = "0.1.0"\n' > gitlib/va.toml
  $ printf 'pub fn value(): i32 { return 7 }\n' > gitlib/src/lib.va
  $ (cd gitlib && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm init && git tag v0.1.0)
  $ printf 'const gitlib = @import("gitlib")\nfn main(): i32 { return gitlib.value() }\n' > app3/src/main.va
  $ printf 'name = "app3"\nversion = "0.1.0"\n[dependencies]\ngitlib = { git = "%s/gitlib" }\n' "$PWD" > app3/va.toml
  $ (cd app3 && ../../../src/main.exe update 2>&1 | grep -c 'no pinned revision'); true
  1
  $ printf 'name = "app3"\nversion = "0.1.0"\n[dependencies]\ngitlib = { git = "%s/gitlib", tag = "v0.1.0" }\n' "$PWD" > app3/va.toml
  $ (cd app3 && ../../../src/main.exe update > /dev/null)
  $ grep -cE 'git:.*@[0-9a-f]{40} sha256:[0-9a-f]{64}$' app3/va.lock; true
  1
  $ ../../src/main.exe check app3/src/main.va; echo $?
  0
  $ printf 'pub fn value(): i32 { return 8 }\n' > app3/.va-deps/gitlib/src/lib.va
  $ ../../src/main.exe check app3/src/main.va 2>&1 | grep -c 'va.lock is stale'; true
  1

Tarball dependencies must pin their SHA-256; a wrong hash is refused
before unpacking, and the verified archive hash lands in va.lock:

  $ mkdir -p tarlib/src app4/src
  $ printf 'name = "tarlib"\nversion = "0.2.0"\n' > tarlib/va.toml
  $ printf 'pub fn value(): i32 { return 9 }\n' > tarlib/src/lib.va
  $ tar -czf tarlib.tar.gz tarlib
  $ SHA=$(sha256sum tarlib.tar.gz | cut -d' ' -f1)
  $ printf 'const tarlib = @import("tarlib")\nfn main(): i32 { return tarlib.value() }\n' > app4/src/main.va
  $ printf 'name = "app4"\nversion = "0.1.0"\n[dependencies]\ntarlib = { url = "file://%s/tarlib.tar.gz" }\n' "$PWD" > app4/va.toml
  $ (cd app4 && ../../../src/main.exe update 2>&1 | grep -c 'has no sha256'); true
  1
  $ printf 'name = "app4"\nversion = "0.1.0"\n[dependencies]\ntarlib = { url = "file://%s/tarlib.tar.gz", sha256 = "%s" }\n' "$PWD" "$SHA" > app4/va.toml
  $ (cd app4 && ../../../src/main.exe update > /dev/null)
  $ grep -c "url:.*#sha256:$SHA sha256:" app4/va.lock; true
  1
  $ ../../src/main.exe check app4/src/main.va; echo $?
  0

Standard library packages need no declaration, and a dependency entry
named like one is an error: dependencies are for third-party and
local packages, not aliases for the standard library.

  $ mkdir -p app5/src
  $ printf 'const mem = @import("mem")\nfn main(): i32 { _ = mem.AllocError.OutOfMemory\n return 0 }\n' > app5/src/main.va
  $ printf 'name = "app5"\nversion = "0.1.0"\n' > app5/va.toml
  $ ../../src/main.exe check app5/src/main.va; echo $?
  0
  $ printf 'name = "app5"\nversion = "0.1.0"\n[dependencies]\nmem = { path = "../mem" }\n' > app5/va.toml
  $ ../../src/main.exe check app5/src/main.va 2>&1 | grep -c 'names a standard library package'; ../../src/main.exe check app5/src/main.va 2>/dev/null; echo exit=$?
  1
  exit=1

[alias] is import shorthand for a package, module, or folder with a
long path. It is separate from [dependencies]: dependencies bring in
third-party and local packages, standard library packages need no
declaration, and an alias only shortens the spelling. The target
keeps its identity, so a value from the alias form is the same type
as from the long form.

  $ mkdir -p app6/src/shared/deep app6/src/nested
  $ printf 'pub fn answer(): i32 { return 42 }\n' > app6/src/shared/deep/utils.va
  $ printf 'pub fn folder_answer(): i32 { return 7 }\n' > app6/src/shared/index.va
  $ printf 'name = "app6"\nversion = "0.1.0"\n[alias]\nutils = "src/shared/deep/utils"\nshared = "./src/shared"\nmemory = "mem"\n' > app6/va.toml
  $ printf 'const utils = @import("utils")\nconst shared = @import("shared")\nconst memory = @import("memory")\nconst mem = @import("mem")\nfn main(): i32 { const e: memory.AllocError = mem.AllocError.OutOfMemory\n if e != memory.AllocError.OutOfMemory { return 1 }\n return utils.answer() + shared.folder_answer() - 49 }\n' > app6/src/nested/main.va
  $ ../../src/main.exe run app6/src/nested/main.va; echo exit=$?
  exit=0

An alias may point at a sibling package entry file, as the
standard library's own manifests do. The manifest sanctions
crossing the package boundary, and the target keeps the package
identity, so the alias form and the package-name form are one
module. A written relative import still may not cross, and a
missing alias target names the declaration:

  $ mkdir -p stdlib/fmt stdlib/collections stdlib/mem
  $ printf 'name = "fmt"\nversion = "0.1.0"\nedition = "2026"\nentry = "lib.va"\n\n[alias]\nhelper = "../collections/lib.va"\n' > stdlib/fmt/va.toml
  $ printf 'name = "collections"\nversion = "0.1.0"\nedition = "2026"\nentry = "lib.va"\n' > stdlib/collections/va.toml
  $ printf 'pub struct Box { pub x: i64 }\npub fn answer(): i64 { return 42 }\n' > stdlib/collections/lib.va
  $ printf 'pub fn x(): i64 { return 1 }\n' > stdlib/mem/lib.va
  $ printf 'const helper = @import("helper")\nconst collections = @import("collections")\npub fn get(b: helper.Box): collections.Box { return b }\npub fn answer(): i64 { return helper.answer() }\n' > stdlib/fmt/lib.va
  $ VA_STDLIB_DIR=$PWD/stdlib ../../src/main.exe check stdlib/fmt/lib.va; echo exit=$?
  exit=0
  $ printf 'name = "fmt"\nversion = "0.1.0"\nedition = "2026"\nentry = "lib.va"\n\n[alias]\nhelper = "../nope/lib.va"\n' > stdlib/fmt/va.toml
  $ VA_STDLIB_DIR=$PWD/stdlib ../../src/main.exe check stdlib/fmt/lib.va 2>&1 | grep -c 'import alias `helper` in va.toml'; true
  1
  $ printf 'name = "fmt"\nversion = "0.1.0"\nedition = "2026"\nentry = "lib.va"\n' > stdlib/fmt/va.toml
  $ printf 'const helper = @import("../collections/lib.va")\npub fn answer(): i64 { return helper.answer() }\n' > stdlib/fmt/lib.va
  $ VA_STDLIB_DIR=$PWD/stdlib ../../src/main.exe check stdlib/fmt/lib.va 2>&1 | grep -c 'crosses a package boundary'; true
  1

An alias may not shadow a standard library name, repeat, collide
with a dependency, or refer to itself:

  $ printf 'name = "app6"\nversion = "0.1.0"\n[alias]\nmem = "heap"\n' > app6/va.toml
  $ ../../src/main.exe check app6/src/nested/main.va 2>&1 | grep -c 'names a standard library package'; true
  1
  $ printf 'name = "app6"\nversion = "0.1.0"\n[alias]\nloop = "loop"\n' > app6/va.toml
  $ printf 'const loop = @import("loop")\nfn main(): i32 { return 0 }\n' > app6/src/nested/main.va
  $ ../../src/main.exe check app6/src/nested/main.va 2>&1 | grep -c 'refers to itself'; true
  1

A dependency package's [link] libs reach the final link, so a
library shipping a system-library requirement cannot silently fail
to link in its consumers. A bogus library in the dependency fails
the consumer build at link time:

  $ mkdir -p linklib linkapp
  $ printf 'name = "linklib"\nversion = "0.1.0"\nedition = "2026"\nentry = "lib.va"\n\n[link]\nlibs = ["nonexistentgate6"]\n' > linklib/va.toml
  $ printf 'pub fn answer(): i32 { return 42 }\n' > linklib/lib.va
  $ printf 'name = "linkapp"\nversion = "0.1.0"\nedition = "2026"\n\n[dependencies]\nlinklib = { path = "../linklib" }\n' > linkapp/va.toml
  $ printf 'const l = @import("linklib")\nfn main(): i32 { return l.answer() - 42 }\n' > linkapp/main.va
  $ cd linkapp && ../../../src/main.exe update > /dev/null && ../../../src/main.exe build -o linkapp-bin 2>&1 | grep -c 'unable to find library -lnonexistentgate6'; true
  1
  $ cd ..
