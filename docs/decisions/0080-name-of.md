# 0080: `@name_of` for enum variant names, and no package prelude

Status: Accepted (user rulings 2026-12-29); D2 superseded by decision 0084

## Context

Two surprises from one probe program. First, `fmt.println` and
`io.IoError` resolved without importing `fmt` or `io`: standard
library package names were magic bare names in the checker, so a
program that imported only `builtin` could print and name error
types it never asked for. Second, printing `builtin.os` with `{}`
produced `0`, the backing integer, with no way to ask for the
variant name. The design docs named neither `name_of` nor
`tag_name`; the intrinsic set is closed, so adding one needs a
recorded ruling.

## Decision

### D1: No prelude; only imported aliases resolve

There is no prelude. A standard library package name (`builtin`,
`mem`, `heap`, `collections`, `string`, `fmt`, `io`, `fs`, `math`,
`os`, `process`, `time`, `thread`, `sync`, `backdrop`, `testing`,
`debug`, `sys`) resolves only through an alias the program bound
with `@import`, in expression, type, pattern, and record-literal
positions alike. An unimported package name is a plain unknown-name
error that suggests the import:

```text
error[E0200]: `fmt` is not defined here. Import it first: `const fmt = @import("fmt")`
```

Importing under a different name (`const f = @import("fmt")`) does
not unlock the bare name. A local binding or user module that
happens to share a package name still resolves as itself.

### D2: `@name_of(x): str` returns the variant name (superseded by 0084)

`@name_of` joins the closed intrinsic set. It takes one enum value
(ordinary enums, payload enums, error enums, and the `builtin`
fact enums) and returns the variant name as a `str`:
`@name_of(builtin.os)` is `"linux"` on a Linux target. It works in
`comptime const` position. A non-enum argument is a plain compile
error suggesting the enum form. The name is `name_of`, not
`tag_name`.

### D3: `{}` formatting of an enum prints the backing integer

Formatting an enum with `{}` keeps printing its backing integer
(the discriminant, counting from 0 in declaration order), so
`os={}` with `builtin.os` prints `os=0` on Linux. This is not a
compile error. The variant name is explicit: write
`@variant_of(builtin.os)` when you want `linux` (decision 0084).
