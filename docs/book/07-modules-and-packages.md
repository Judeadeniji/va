# Modules and packages

## Imports

`@import` is a compiler intrinsic that returns a module namespace. Bind it
with `const`:

```va
const fmt = @import("fmt")
```

That line is a fragment; chapter 1 shows it in a full program. Standard
library packages use short paths such as `"fmt"`, `"io"`, `"thread"`. There
is no `std.` prefix.

Local files import by relative path. Given `helper.va`:

```va
pub fn answer(): i32 {
  return 42
}
```

a sibling file can use it:

```va
const helper = @import("./helper")

fn main(): i32 {
  return helper.answer()
}
```

Only `pub` items are visible across modules. Re-exports and diamond imports
work; an unknown import is one clear diagnostic, not a cascade.

## Packages

A package has a `va.toml` manifest: name, version, entry point, and
dependencies. `va new` and `va init` create one.

```sh
va add mylib ../mylib   # add a path dependency
va remove mylib         # remove it
va update               # resolve and lock dependencies
va publish              # publish to a registry
```

Dependencies are locked in a lockfile with hashes, so builds are
reproducible. Path, git, and tarball dependencies are supported. A local
registry publish and fetch round-trip works today; an official hosted
registry is not deployed yet.
