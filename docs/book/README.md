# The VA Book

VA is a systems programming language. It is built for programs that need to be
fast, predictable, and honest about what they cost: no hidden runtime doing work
behind your back, no garbage collector pausing your program, no allocator
quietly chosen for you, and checked operations that panic instead of
corrupting memory. Manual memory ownership is a contract the compiler
states plainly rather than a proof it pretends to have: safe VA code
can still double free and use freed memory, and this book never claims
otherwise. Memory is explicit. Errors are values you can see in a function
signature. Concurrency is structured, so work you start has a clear owner and a
clear end.

This book teaches VA from the beginning. It assumes you can program in some
language already, but it does not assume you know systems programming, manual
memory management, or any particular other language. Where VA differs from
languages you may know, the book says so plainly and shows you the error message
you will get if you write the other language's syntax by habit.

## Who this book is for

Read this book if you want to write programs where the machine matters: command
line tools, servers, embedded firmware, game engines, compilers, or anything
else where performance and control are the point. Read it also if you are simply
curious about how a language can offer safety without hiding the machine from
you.

You do not need to be an expert. You do need to be willing to be explicit. VA
asks you to say who owns memory, which errors a function can return, and where
concurrent work ends. In exchange, the compiler checks those decisions and the
resulting program does what the source says it does, with nothing extra
happening offstage.

## How to read this book

The chapters are a tutorial and they build on each other. Read them in order, at
least the first time. Chapter 1 gets the compiler running and prints your first
output. Chapter 2 builds one small program end to end and introduces, briefly,
most of the ideas the rest of the book then explains properly. Later chapters
take one topic at a time: bindings, types, functions, data modeling, errors,
memory, compile time programming, modules, the standard library,
concurrency, and systems work.

Each chapter follows the same rhythm. It starts with why the topic exists,
states the rules, works through examples, shows common mistakes together with
the real diagnostics the compiler prints, and ends with a summary and exercises.
Do the exercises. They only use material from the chapter you just read, and
writing the code yourself is how the rules become habits.

The appendices are reference material, not tutorial. Appendix A is the syntax in
one place. Appendix B lists the compiler intrinsics, the built in operations
spelled with an `@`. Appendix C is the command line reference. Appendix D is a
guide for AI coding agents working in VA codebases: if you use an agent to write
VA, point it there first, and if you are an agent, start there and then read the
chapters you need.

## A note on code samples

Code samples follow a strict convention, so you always know what you are looking
at.

A block fenced as `va` is a complete program. You can save it to a file, compile
it, and run it as shown, and the output printed after it is the output it
actually produces. Every such program in this book was compiled and run against
the compiler before publication, and checked for every declared target:
Linux, Windows, and macOS on x86_64, Linux on aarch64, freestanding, and
WASI. Where a program is hosted or uses threads, the chapters say which
targets reject it and why; everywhere else it checks clean on all of them.
The one exception is a program shown in a
common mistakes section: it is still complete, but it is complete and wrong on
purpose, and the diagnostic printed after it is the one the compiler really
produces.

A block fenced as `va-fragment` is a fragment: a few lines lifted out of context
to make one point. Fragments are always introduced as fragments in the
surrounding text. They will not compile on their own, because they are missing
the declarations around them. If you want to experiment with a fragment, paste
it into a complete program from the same chapter.

Shell commands are fenced as `sh`, and program output as `text`.

VA code in this book is indented with four spaces, matching `va fmt`, the
formatter. Run the formatter on your own code to keep it in canonical style.

## Honest status

VA is young, and this book will not pretend otherwise. Here is where things
stand at the time of writing.

What works today:

- The compiler core: parsing, name resolution, type checking, and code
  generation to native executables, with checked arithmetic and bounds checks in
  the safe subset.
- The tooling: `va new`, `va run`, `va build`, `va check`, `va test`, `va fmt`,
  `va dump`, the language server, and the rest of the commands listed in chapter
  1 and appendix C. Packages resolve from path dependencies and from a local,
  directory-based registry (`va publish`, then `VA_REGISTRY` for consumers),
  with resolutions pinned in `va.lock`.
- Formatted printing through the runtime: `fmt.println` and friends work, as
  chapter 1 shows, and errors from printing are ordinary error values you
  propagate with `?`. Stdout is buffered (line-buffered on a terminal,
  block-buffered otherwise, flushed on normal exit, on error return from
  `main`, and before a panic message; `io.flush_stdout(bd)` flushes on
  demand). Stderr is never buffered.
- Type functions and methods across modules: a `pub` generic instantiates
  through its import binding, including re-exported generics, and methods,
  ordinary and generic, resolve with dot syntax across module boundaries,
  as chapters 6 and 9 show.
- Vectors: `vec(T, N)` values (numeric or `bool` lanes, `N` a power of
  two from 2 to 64) with elementwise operations, wrapping (`+%`) and
  saturating (`+|`) operators, bounds-checked slice loads and stores
  (`@vec_load` and `@vec_store`), `@shuffle` with `-1` zero lanes,
  `@select`, and fixed pairwise-tree reductions, as chapter 4 shows.
  Vectors up to 64 bytes pass as register values inside VA; wider
  vectors pass through a caller-owned copy. Either way a parameter
  holds the value the argument had when it was evaluated.
- Concurrency and cancellation: 1:1 OS threads with must-consume join
  handles and structured scopes, `backdrop.Backdrop` views passed first
  to blocking calls, and the owning `backdrop.OwnedBackdrop` plus
  `CancelSource` pair from `backdrop.with_cancel(alloc)`, both
  must-consume and movable across threads. The `sync` package has
  atomics and the blocking primitives: `Mutex(T)`, `RwLock(T)`,
  `Frozen(T)`, bounded, unbounded, and bytes channels, `Once`,
  `OnceValue(T)`, `Semaphore`, `WaitGroup`, and `Condvar`, with
  must-consume handles finished by `deinit()` or `close()` exactly
  once, as chapter 12 shows.
- C interop in both directions: `extern "c"` declarations called inside
  `unsafe`, and `pub extern "c"` functions with bodies exported to C,
  with libc linked only when a `gnu`, `musl`, or `msvc` ABI is selected,
  as chapter 13 shows.
- Test and bench blocks in source, run by `va test` and `va bench` with
  `--filter`, as chapter 14 shows. There is no separate unit-test
  framework to import; a test fails by panicking.
- The standard library: fifteen packages of ordinary VA source, each a
  real package with its own `va.toml` and `lib.va` entry (`mem`, `heap`,
  `collections`, `sync`, `backdrop`, `io`, `fmt`, `fs`, `math`, `os`,
  `process`, `string`, `testing`, `thread`, `time`) with explicit
  allocators passed by value, including page, GPA, and debug, growable
  `List(T)` and `Map(K, V)` collections, stream adapters, and calendar
  and UTF-8 helpers, as chapter 11 shows. Fields are private by
  default and operations are methods on the receiver, so the library
  is used through its method surface, not by reaching into storage.

What does not exist yet:

- No `net` package: networking is deferred by design. No `debug`
  package either, and `testing` is only the failing allocator so far.
  There is no buffered reader or writer type in `io` yet; only stdout
  itself is buffered, as noted above.
- The hosted layer and the thread runtime run on Linux (x86_64 and
  aarch64). On macOS, Windows, and WASI the hosted signatures check but
  cancellation wake behaviour is unverified, and `thread.spawn` and
  `thread.scope` are compile errors naming the target there and on
  freestanding targets. Chapters 11 and 12 list exactly what is
  missing.
- No official hosted registry yet: the registry that works today is a
  local directory. `va update --registry DIR` accepts the flag but does
  not honor it yet, so consumers set `VA_REGISTRY`. Git and tarball
  dependencies are parsed and locked, but fetching and importing
  through them is not yet reliable; prefer path dependencies or the
  local registry.
- Returning a capturing closure is rejected even with an `fn[alloc]`
  return type: the allocated-environment form is designed but not yet
  implemented. Joining a thread is not cancellable yet, and container
  values such as `collections.List(T)` cannot be channel elements or
  mutex payloads yet.
- The safety promise is not met yet. Checked operations panic instead
  of invoking undefined behavior, but safe VA code can still double
  free and use freed memory through the manual allocator contract, so
  no zero-undefined-behavior claim is made for safe code today.

The practical consequence: VA today is a language you can learn, build small and
medium programs in, and evaluate seriously, but not yet one with a mature
ecosystem. The book teaches the language as it is, marks the gaps where they
affect you, and never shows you an API that does not exist.

## Contents

- [README](README.md): this introduction.
1. [Getting started](01-getting-started.md)
2. [A first real program](02-first-program.md)
3. [Bindings and values](03-bindings-and-values.md)
4. [Types](04-types.md)
5. [Functions and control flow](05-functions-and-control-flow.md)
6. [Structs, enums, and methods](06-structs-enums-methods.md)
7. [Errors and optionals](07-errors-and-optionals.md)
8. [Memory](08-memory.md)
9. [Type functions and comptime](09-type-functions-and-comptime.md)
10. [Modules and packages](10-modules-and-packages.md)
11. [The standard library](11-standard-library.md)
12. [Concurrency](12-concurrency.md)
13. [Systems programming and FFI](13-systems-and-ffi.md)
14. [Tooling](14-tooling.md)
15. [Diagnostics](15-diagnostics.md)

Appendices:

- [Appendix A: Syntax reference](appendix-a-syntax.md)
- [Appendix B: Intrinsics](appendix-b-intrinsics.md)
- [Appendix C: Command line reference](appendix-c-cli.md)
- [Appendix D: Guide for AI agents](appendix-d-agent-guide.md)

Start with [chapter 1](01-getting-started.md). By the end of it you will have a
compiler, a package, and a program that prints.
