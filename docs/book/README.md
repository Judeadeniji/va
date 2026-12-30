# The VA Book

VA is a systems programming language. It is built for programs that need to be
fast, predictable, and honest about what they cost: no hidden runtime doing work
behind your back, no garbage collector pausing your program, no allocator
quietly chosen for you, and checked operations that panic instead of
corrupting memory. Manual memory ownership is a contract the compiler
states plainly rather than a proof it pretends to have. Memory is explicit. Errors are values you can see in a function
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
  1 and appendix C.
- Formatted printing through the runtime: `fmt.println` and friends work, as
  chapter 1 shows, and errors from printing are ordinary error values you
  propagate with `?`.
- Type functions and methods across modules: a `pub` generic instantiates
  through its import binding, including re-exported generics, and methods,
  ordinary and generic, resolve with dot syntax across module boundaries,
  as chapters 6 and 9 show.
- The standard library: fourteen packages of ordinary VA source
  (`mem`, `heap`, `collections`, `io`, `fmt`, `math`, `time`, `string`,
  `testing`, and the hosted `fs`, `os`, `process`, `thread`,
  `backdrop`) with explicit allocators including page, GPA, and debug,
  growable `List(T)` and `Map(K, V)` collections, stream adapters, and
  calendar and UTF-8 helpers, as chapter 11 shows.

What does not exist yet:

- `net` and `sync`: no networking, and no mutex/channel package yet.
  The hosted packages that exist run on Linux; other targets are
  check-only until their platform layers land. Chapter 11 lists exactly
  what is missing.
- SIMD shuffle, select, and reductions. Vector types, elementwise
  operations, and bounds-checked slice loads and stores work
  (chapter 4); rearranging lanes and reducing them to a scalar do
  not exist yet.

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
