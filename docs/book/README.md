# The VA Book

VA is a systems programming language with explicit memory, errors as values,
structured concurrency, and no hidden runtime. This book teaches the language
as it works today, for human readers and for coding agents.

Every complete program in this book was compiled and run with the current
compiler. Code marked as a fragment is not a complete program.

Honest status: the compiler core and tooling are built. Printing through
`fmt` and `io` works. The full standard library packages are not yet written,
so chapters that touch the library say so where it matters.

## Contents

1. [Getting started](01-getting-started.md)
2. [Bindings and values](02-bindings-and-values.md)
3. [Functions and control flow](03-functions-and-control-flow.md)
4. [Errors and optionals](04-errors-and-optionals.md)
5. [Memory](05-memory.md)
6. [Structs, enums, methods, visibility, namespaces](06-structs-enums-methods.md)
7. [Modules and packages](07-modules-and-packages.md)
8. [Concurrency](08-concurrency.md)
9. [Comptime and intrinsics](09-comptime-and-intrinsics.md)
10. [Tooling](10-tooling.md)
11. [Diagnostics](11-diagnostics.md)
12. [Agent guide](12-agent-guide.md)

Agents in a hurry: read chapter 12 first, then the chapter for the feature
you are about to write.
