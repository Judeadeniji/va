Gate 2 package layout: convention entry beside va.toml, flat src/ code,
init preserving an existing entry, directory imports grouping around the
resolved entry, and publish artifacts limited to reachable files with a
hash a dry run predicts exactly.

Templates put main.va beside va.toml and keep src/ for flat code:

  $ ../../src/main.exe new demo
  created package demo
  next: cd demo && va run
  $ ls demo
  main.va
  src
  va.toml
  $ ls demo/src; echo src-listed
  src-listed
  $ (cd demo && ../../../src/main.exe run); echo exit=$?
  exit=0

Init in an empty directory makes the same layout:

  $ mkdir fresh && (cd fresh && ../../../src/main.exe init && ls && ../../../src/main.exe run); echo exit=$?
  initialized package fresh
  next: va run
  main.va
  src
  va.toml
  exit=0

Init in a directory whose only entry is src/main.va names it
explicitly with bin in va.toml (there is no src/main.va default)
instead of adding a second entry beside va.toml:

  $ mkdir -p flat/src
  $ printf 'fn main(): i32 { return 7 }\n' > flat/src/main.va
  $ (cd flat && ../../../src/main.exe init && ls && grep bin va.toml && cat src/main.va && ../../../src/main.exe run); echo exit=$?
  initialized package flat
  next: va run
  src
  va.toml
  bin = "src/main.va"
  fn main(): i32 { return 7 }
  exit=7

A directory import of a package groups around its convention entry
beside va.toml, with flat src/ files as the rest of the package module:

  $ mkdir -p greeter/src
  $ printf 'name = "greeter"\nversion = "0.1.0"\nedition = "2026"\n' > greeter/va.toml
  $ printf 'pub fn answer(): i32 { return helper() }\n' > greeter/lib.va
  $ printf 'pub fn helper(): i32 { return 42 }\n' > greeter/src/helper.va
  $ printf 'const greeter = @import("./greeter")\nfn main(): i32 { return greeter.answer() }\n' > usegreeter.va
  $ ../../src/main.exe run usegreeter.va; echo exit=$?
  exit=42

A declared entry wins; there is no src/lib.va probe behind it:

  $ mkdir -p declared/api declared/src
  $ printf 'name = "declared"\nversion = "0.1.0"\nedition = "2026"\nentry = "api/entry.va"\n' > declared/va.toml
  $ printf 'pub fn answer(): i32 { return 42 }\n' > declared/api/entry.va
  $ printf 'pub fn answer(): i32 { return 1 }\n' > declared/src/lib.va
  $ printf 'const declared = @import("./declared")\nfn main(): i32 { return declared.answer() }\n' > usedeclared.va
  $ ../../src/main.exe run usedeclared.va; echo exit=$?
  exit=42

Publishing ships only reachable files: va.toml, the entry, and what it
imports. Examples and nested packages stay out, the file list is
sorted, and the dry-run hash is the published hash:

  $ mkdir -p libpkg/src libpkg/examples libpkg/nested
  $ printf 'name = "libpkg"\nversion = "0.1.0"\nedition = "2026"\n' > libpkg/va.toml
  $ printf 'const helper = @import("./src/helper")\npub fn answer(): i32 { return helper.value() }\n' > libpkg/lib.va
  $ printf 'pub fn value(): i32 { return 42 }\n' > libpkg/src/helper.va
  $ printf 'pub fn unused(): i32 { return 0 }\n' > libpkg/examples/extra.va
  $ printf 'name = "nested"\nversion = "0.1.0"\nedition = "2026"\n' > libpkg/nested/va.toml
  $ printf 'pub fn inner(): i32 { return 1 }\n' > libpkg/nested/lib.va
  $ cd libpkg
  $ ../../../src/main.exe publish --dry-run --registry ../reg > dry.out 2>&1; echo exit=$?
  exit=0
  $ sed -E 's/hash [0-9a-f]+/hash HASH/; s/hashes to [0-9a-f]+/hashes to HASH/' dry.out
  dry run: would publish libpkg 0.1.0 (3 files, hash HASH) to ../reg/libpkg/0.1.0
  lib.va
  src/helper.va
  va.toml
  $ ../../../src/main.exe publish --registry ../reg > pub.out 2>&1; echo exit=$?
  exit=0
  $ sed -E 's/hash [0-9a-f]+/hash HASH/; s/hashes to [0-9a-f]+/hashes to HASH/' pub.out
  published libpkg 0.1.0 (3 files, hash HASH) to ../reg/libpkg/0.1.0
  $ test "$(grep -oE 'hash [0-9a-f]+' dry.out)" = "$(grep -oE 'hash [0-9a-f]+' pub.out)" && echo hashes-match
  hashes-match
  $ find ../reg -type f | sort
  ../reg/libpkg/0.1.0/lib.va
  ../reg/libpkg/0.1.0/src/helper.va
  ../reg/libpkg/0.1.0/va.toml

Publishing the same version again is a duplicate, and changing the
code makes it a conflict; both are rejected, in dry runs too:

  $ ../../../src/main.exe publish --registry ../reg > dup.out 2>&1; echo exit=$?
  exit=1
  $ sed -E 's/hash [0-9a-f]+/hash HASH/; s/hashes to [0-9a-f]+/hashes to HASH/' dup.out
  error: libpkg 0.1.0 is already in the local registry at ../reg/libpkg/0.1.0 with the same hash HASH. Bump the version in va.toml to publish a new one
  $ printf 'const helper = @import("./src/helper")\npub fn answer(): i32 { return helper.value() + 1 }\n' > libpkg2.va && mv libpkg2.va lib.va
  $ ../../../src/main.exe publish --dry-run --registry ../reg > conflict.out 2>&1; echo exit=$?
  exit=1
  $ sed -E 's/hash [0-9a-f]+/hash HASH/; s/hashes to [0-9a-f]+/hashes to HASH/' conflict.out
  error: libpkg 0.1.0 is already in the local registry at ../reg/libpkg/0.1.0 with different content (this package hashes to HASH), so publishing would silently replace a released version. Bump the version in va.toml to publish a new one
  $ cd ..
