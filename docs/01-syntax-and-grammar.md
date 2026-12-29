# 01 — Syntax and grammar

**Status:** Working draft. Nothing here is ratified.

## Scope

Source encoding, lexical structure, the grammar, surface style, and the
formatter contract. This document owns the question "what does a VA file look
like", not "what does a VA program mean".

## Lexical structure

### D-SYN-1 — Source encoding

**Status: Accepted (2026-12-19).**

UTF-8, no byte-order mark. The lexer accepts LF and CRLF and
normalises to LF internally. A file containing invalid UTF-8 is an error, not a
warning.

**Why.** One encoding removes an entire class of platform questions. Rejecting
invalid UTF-8 early means string handling later can assume well-formed input.

**Alternatives.** Latin-1 passthrough (rejected: makes strings untyped bytes);
allowing arbitrary bytes in source (rejected: hides mistakes in string
literals).

### D-SYN-2 — Statements end at newlines; there are no semicolons

**Status: Accepted (2026-12-19).**

**Decision.** A statement ends at the end of a line. `;` is not part of the
language — it is not an empty statement, not an optional terminator, and not
allowed at the end of a line.

A line continues onto the next when it is syntactically incomplete:

- inside an unclosed `(`, `[`, or `{`;
- ending with a binary operator, `,`, `:`, `=`, or a member-access `.`;
- after a `fn` signature's `:` with no return type yet.

The formatter decides where to break long expressions, and because the
continuation rule is defined by the grammar, a formatted file and a hand-written
file parse the same way.

**Why.** This is the Zig and Odin rule, and it fits the chosen surface. It also
removes the formatter's most annoying job: deciding whether to put a `;` at the
end of a wrapped expression.

**Alternatives.** Semicolons required (C, Rust). Rejected by decision.
Go's automatic semicolon insertion, where a newline terminates a statement
unless the line ends in a token from a fixed list. Rejected: the rule is
invisible at the call site and produces errors that are hard to explain.

**The cost, stated plainly.** A line break in the middle of an expression is a
syntax error unless the line is left syntactically incomplete. That is why the
continuation rule above is part of the language rather than an implementation
detail.

### D-SYN-3 — Comments

**Status: Accepted (2026-12-19), amended to include JSDoc-style documentation
blocks.**

```
// line comment
/* block comment, /* nestable */ */

/// line documentation comment; attaches to the next declaration
/// may be repeated for multiple lines

/**
 * JSDoc-style documentation block; attaches to the next declaration.
 *
 * @param {str} path    the file to read
 * @returns {Config | error}   the parsed configuration
 * @type {u64}         (on bindings, fields, and type declarations)
 * @deprecated          use load_config instead
 * @example
 *     const c = load_config("va.toml")?
 */
```

Block comments nest. Documentation comes in two equivalent forms, both read by
the doc generator and attached to the following declaration:

- **`///` line docs**, for one-line and short descriptions.
- **`/** ... */` JSDoc blocks**, with leading `*` alignment and tags. These are
  the full form and support the tags below.

**JSDoc tags recognised in v0:** `@param {T} name`, `@returns {T}`,
`@type {T}` (bindings, fields, type declarations), `@deprecated`,
`@example`, `@see`. Types are written as VA types inside braces.

**Types in tags are checked, not decorative.** Where a tag carries a type
(`{str}`, `{Config | error}`), the compiler compares it with the declared type and
warns on a mismatch. Documentation that disagrees with the signature is a
footgun, so the compiler points it out like any other mismatch. Tags on
declarations that cannot take them (e.g. `@param` on a struct) are warnings,
not errors, so doc tooling can evolve without breaking builds.

**Why.** Nesting prevents the classic "commented-out code breaks the file"
failure. `///` is the quick form; JSDoc blocks are familiar to TypeScript and
JavaScript users and give the doc generator structured tags instead of
free text. A single comment syntax with two shapes avoids guessing.

**Alternatives.** `///` only (rejected by decision: JSDoc blocks are in).
Non-nesting block comments (C). Doc comments with separate keywords (Rust's
`#[doc]`) — rejected: no attribute machinery for docs.

### D-SYN-4 — Literals

**Status: Accepted (2026-12-19), with hex floats kept and fenced multiline
strings.**

| Kind | Forms | Notes |
| --- | --- | --- |
| Integer | `123`, `0xFF`, `0o755`, `0b1010`, `1_000_000` | No leading-zero octal. `_` separators allowed anywhere except first and last. |
| Float | `1.0`, `1e9`, `1.5e-3`, `0x1p3` | Hex floats included. No implicit int-to-float literal conversion; `1.0` is a float, `1` is an integer. |
| String | `"text\n"`, `r"no \escapes"` | UTF-8, escapes `\n \t \\ \" \0 \xNN \u{...}`. |
| Fenced string | ```` ```...``` ```` | Multi-line, raw: content is taken literally, newlines preserved, no escapes and no interpolation. |
| Char | `'a'`, `'\n'`, `'\u{1F600}'` | A Unicode scalar value, type `char`, not a byte. |
| Bool | `true`, `false` | Keywords, not identifiers. |

**Fenced strings.** Three backticks open and three close the string:

````
const template = ```
  Hello, {name}!
  This is raw text: \n stays two characters.
  ```
````

Rules: content between the fences is taken literally (no escapes, no
interpolation); the newline immediately after the opening fence is dropped; the
closing fence's leading whitespace is not stripped from the content, so what
you see between the fences is what you get; a backtick inside the content is
allowed; only three consecutive backticks close the string.

**Why.** Hex floats cost one lexer rule and are useful for bit-exact constants.
Backtick fences are already how people quote multiline text and code, and they
do not collide with `"` escapes: single-line strings stay escaped, fenced
strings stay raw. No `"""` form, so there is one way to write each thing.

**Alternatives.** `"""` triple-quote strings (rejected by decision: fenced
backticks are in). Type suffixes on numeric literals (`10u32`) — **not** part
of the language; inference plus explicit casts covers it. Raw single-line
strings `r"..."` remain for regexes and paths that fit on one line.

### D-SYN-5 — Identifiers and keywords

**Status: Accepted (2026-12-19), amended by keyword removals and additions.**

Identifiers match `[A-Za-z_][A-Za-z0-9_]*`. ASCII only in v0. Keywords are
reserved globally; there is no general contextual-keyword machinery. Two
exceptions are deliberate: `test` is contextual (recognised only at item
position as `test "name" { ... }`), and `package` is contextual inside
`pub(package)` (D-MOD-3).

**Frozen keyword list:**

```
fn var const type struct enum pub return if else
switch case for while break continue defer errdefer true false null
in is comptime extern asm unsafe error
```

**Removed by decision:** `let`, `union`, `import`, `loop`, `as`, `distinct`,
`undefined`. Their replacements and consequences:

- `let` is removed. `const` is a **runtime immutable** binding by default:
  its value is stored at run time and cannot be reassigned (except by shadowing
  in a nested scope). `comptime const` declares a true compile-time constant —
  its initializer must be computable at compile time. Immutable runtime
  bindings use `const` (`const name = expr` or `const name: T = expr`); `var`
  marks mutable runtime bindings. A bare `name = expr` only reassigns an
  existing `var`; it never declares. There is no `val` keyword.
- `union` is removed. Union types follow TypeScript and are written with `|`
  (D-TYP-16). There is no untagged `union` type keyword; C-style untagged
  storage is Q-TYP-12 / Q-SYS-7.
- `import` is removed from syntax. `@import("path")` is a compiler intrinsic
  returning a module namespace (D-MOD-2).
- `loop` is removed. Unbounded iteration is `while true { ... }` (D-CTL-3).
- `as` is removed. Explicit conversions use Go-style `T(x)` syntax, e.g.
  `u8(x)` (D-TYP-12).
- `distinct` is removed. Types are nominal by default (D-TYP-13); a nominal
  wrapper is an ordinary `struct` or `enum` declaration (Q-TYP-11 closed).
- `undefined` is removed. Every value and allocation is initialized on
  creation, by zeroing or by an optional starting at `null` (D-VAL-5); there
  is no uninitialized storage marker.
- `unsafe` remains a keyword and introduces an `unsafe { ... }` block
  (D-SYS-8, accepted).
- `test` is not a keyword; test blocks are recognized contextually
  (D-TOO-3).
- `try` and `catch` are **not** keywords. Exception-style propagation was
  rejected; errors are values, propagated explicitly with postfix `?` and
  inspected with the `@is_error(x)` intrinsic and type narrowing (D-ERR-7,
  D-ERR-8, and D-ERR-3, accepted).

`error` is included in the frozen list because the error-value design uses it as syntax; it was omitted from the earlier draft list. `errdefer` is included alongside `defer` to match the cleanup pair in D-CTL-6. `orelse` was removed by amendment (2026-12-20) in favor of `||`. `const` is a **runtime immutable** binding by default; `comptime const`
is a true compile-time constant. Every declaration carries its keyword:
`const` is immutable and `var` is mutable.

**Why.** ASCII identifiers keep the lexer trivial and avoid normalisation
questions (NFC vs NFD) that have bitten other languages. Reserving keywords
globally means `type` cannot be a variable name, which is a small cost paid
once rather than a parser complication paid forever. Each removal replaces a
keyword with a grammar form that is either clearer (`T(x)`, `A | B`,
`while true`) or a compiler intrinsic (`@import(...)`).

**Alternatives.** Contextual keywords (Rust, Swift) allow nicer field names at
the cost of parser complexity; only `test` and `package` are contextual here.
Unicode identifiers (most modern languages) are a real accessibility question
and are deferred, not rejected. Keeping `let` alongside `const` and `var`
was rejected as an extra keyword for the same role. A `val` keyword for
immutable runtime bindings was also rejected: `const` already fills it.

### D-SYN-6 — Operators and precedence

**Status: Accepted (2026-12-19).** C-like precedence, with one deliberate change: bitwise operators
bind tighter than comparisons are wrong in C, so they are placed *between*
arithmetic and comparison, and mixing them without parentheses is a warning.

| Level | Operators | Associativity |
| --- | --- | --- |
| 1 | `()` `[]` `.` `?` (postfix propagation) | left |
| 2 | unary `-` `!` `~` `&` `*` `@` | prefix |
| 3 | `*` `/` `%` | left |
| 4 | `+` `-` | left |
| 5 | `<<` `>>` | left |
| 6 | `&` | left |
| 7 | `^` | left |
| 8 | `\|` | left |
| 9 | `==` `!=` `<` `<=` `>` `>=` | non-associative |
| 10 | `&&` | left |
| 11 | `\|\|` | left |
| 12 | `..` `..=` | non-associative |
| 13 | `=` `+=` `-=` `*=` `/=` `%=` `&=` `\|=` `^=` `<<=` `>>=` | right, statement only |

**Why.** Non-associative comparisons make `a < b < c` a syntax error instead of a silent bug. Making assignment a statement, not an expression, removes the `if (x = y)` family of mistakes. `%` is remainder, matching C and hardware; `std.math.mod` provides modulo.

**Open sub-questions.** None. `%` is remainder, matching C and hardware
(see Why above). Postfix `?` is error propagation per D-ERR-3 (accepted).
`.?` asserts an optional is present per D-TYP-9 (proposed separately).

### D-SYN-7 — Formatter contract

**Status: Accepted (2026-12-19).** `va fmt` is canonical and non-configurable, in the gofmt model:
4-space indentation, 100-column soft limit, one statement per line, no
alignment of consecutive declarations.

The formatter is defined by the language, not by a config file. If the
formatter and a human disagree, the formatter wins and the human edits the
document.

**Why.** Configurable formatters produce diffs that are about style instead of
substance. A single canonical style makes every VA repository readable without
onboarding.

**Alternatives.** Configurable (rustfmt, clang-format). Rejected for v0; may be
reconsidered if a real need appears.

### D-SYN-8 — Declaration syntax

**Status: Accepted (2026-12-19); binding examples amended by D-VAL-1 and
D-VAL-2.** The surface is TypeScript's and Zig's: `name: Type`, with `var`
marking mutable runtime bindings.

```
const count: u32 = 0      // runtime immutable binding (D-VAL-1)
const greeting = "hello"  // immutable runtime binding, inferred type
var total: i32 = 0        // mutable runtime binding
fn add(a: i32, b: i32): i32 { ... }
struct Point { x: f64, y: f64 }
type Meters = f64
enum Color { Red, Green }
enum(error) FileError { FileNotFound, PermissionDenied }
```

Rules:

- The annotation follows the name: `name: Type`. There is no C-style prefix
  type, and no `name Type`.
- A function's return type follows the parameter list after a colon:
  `fn f(x: i32): i32`.
- `const` declares a **runtime immutable** binding. `comptime const`
  declares a true compile-time constant (D-VAL-2). Mutable runtime bindings
  use `var`. A bare `name = expr` is reassignment of an existing `var` only,
  never a declaration. There is no `val` keyword.
- A binding without an annotation takes its type from the initializer. A
  mutable binding without an initializer requires an annotation and is
  zero-initialized: `var x: i32` (D-VAL-5). `const` and `comptime const`
  require an initializer.
- Type declarations (`struct`, `enum`, `enum(error)`, `type`) do not take a
  binding keyword.

**Why.** `name: Type` reads as "this name has this type", which is how people
describe values. It also keeps the left margin readable when names are long,
and it is what the TypeScript and Zig users we are borrowing from expect.
`const` marks runtime immutable values, `comptime const` marks compile-time
constants (D-VAL-2), and `var` marks mutability. Every declaration spells
out which it is, so a bare `name = expr` unambiguously means reassignment.

**Alternatives.** TypeScript's `const x: number = 1` is a runtime immutable
binding, not a compile-time constant; VA separates those meanings (D-VAL-2).
TypeScript's `let` was removed by D-SYN-5. A `val` keyword was rejected as a
second keyword for the immutable default. C's `int x` and Go's
`var x int` are rejected: both put the type before the name, which does not
scale to long or nested types.

### D-SYN-9 — Evaluation order

**Accepted (user-ratified 2026-12-21; originally accepted 2026-12-20).** Expressions are evaluated left to right, and every subexpression
is evaluated exactly once. There is no unspecified or unsequenced evaluation
order.

- **Calls.** The callee expression is evaluated, then arguments left to right.
  Each argument is fully evaluated before the next argument begins; by-value
  arguments are snapshotted at that point (D-FUN-2). The call happens after all
  arguments are evaluated. The receiver sugar `recv.method(args)` (D-FUN-6) is
  rewritten to `method(&recv, args)` before this rule applies, so the receiver
  is evaluated first: `get_obj().foo(mutate_obj())` evaluates `get_obj()` before
  `mutate_obj()`.
- **Binary and unary operators.** Operands in source order. `&&` and `||`
  short-circuit: the right operand is evaluated only if the left does not
  decide the result. Short-circuiting happens inside the evaluation of a single
  argument; the argument's resulting value is snapshotted only after it
  finishes, before the next argument starts.
- **Conditionals.** `if`/`switch` evaluate the condition or scrutinee first,
  then only the selected arm; unselected arms are never evaluated.
- **Assignment and compound assignment.** The location of the left-hand side is
  evaluated once, first, including any index or field expressions; then the
  right-hand side; then the read-modify-write. So `a[i] += f(&i)` computes
  `a[i]` with the original `i`, then evaluates `f(&i)`, then stores into that
  original location. Runtime checks that establish the location — including a
  slice or array bounds check (D-SAF-1) — happen during that location
  evaluation, so an out-of-range `a[i]` traps before `f(&i)` runs. Codegen may
  not defer the check to the store.
- **Literals and constructors.** Array, struct, and tuple elements in source
  order.
- **Intrinsics and `comptime`.** Same rules; compile-time evaluation is
  deterministic in the same way.

**Why.** C and C++ leave argument evaluation order unspecified, so
`f(x, bump(&x))` changes meaning between compilers and optimization levels.
Fixing one order removes that class of bug at zero runtime cost and makes the
by-value snapshot rule of D-FUN-2 deterministic.

**Alternatives.** Unspecified order (C, C++). Rejected: a portability footgun
and undefined behavior around unsequenced modifications. Right-to-left
evaluation — rejected: source order no longer predicts execution and
`a[i] += rhs` still needs its own location-first rule.

**Open sub-questions.** None for v0. Whether `return expr` is evaluated before
or after `defer` runs stays with Q-MEM-3 in [07 Memory](07-memory.md).

## Grammar

The grammar will live in a single machine-readable file, `grammar/va.ebnf`,
which is the source of truth. The parser is tested against it, and this document
does not duplicate it — duplicated grammars drift.

Until that file exists, the skeleton is:

```
file        := item*
item        := decl
decl        := fn_decl | struct_decl | enum_decl | enum_error_decl | type_decl
             | const_decl | var_decl | extern_decl
fn_decl     := "pub"? "fn" ident "(" params? ")" (":" type)? block
const_decl  := "comptime"? "const" ident (":" type)? "=" expr
var_decl    := "var" ident (":" type)? ("=" expr)?
enum_error_decl := "enum" "(" "error" ")" ident "{" ident ("," ident)* "}"
block       := "{" stmt* "}"
stmt        := decl | expr_stmt | "return" expr? | ...
```

There is no `import` production: `@import("path")` is a compiler intrinsic
(D-MOD-2), so `const io = @import("std/io")` is an ordinary
`const_decl` (a runtime immutable binding, or a compile-time constant with
`comptime`). `var_decl` is the mutable form, and `enum_error_decl`
is the `enum(error)` error enum (D-ERR-8). A bare `name = expr` statement is
assignment to an existing `var` only; it never declares a name.
Statement boundaries are newlines, per D-SYN-2; the grammar file will express
the continuation rule as a line-joining pre-pass in the lexer. The `block`
after a function signature is a statement block: its last expression is not
returned, and a value leaves the function only through `return` (D-CTL-5).
Block, `if`, and `switch` expressions in value position keep their implicit
value.

## Open questions

- **Q-SYN-1** (Closed) Semicolons or newline termination — resolved in
  D-SYN-2: newlines, no semicolons. The remaining edge case is whether a
  trailing `,` continues a line inside a multi-line call; D-SYN-2 says it does.
- **Q-SYN-2** (Closed 2026-12-19; amended 2026-12-29) Yes: blocks are expressions, and `if` and `switch` yield values from their arms. The exception is a function or closure body, which is a statement block: its last expression is not returned, and returning a value takes an explicit `return` (D-CTL-5).
- **Q-SYN-3** (Closed) Generic syntax — resolved in D-TYP-21: there are no
  generics in v0, so `<` is only comparison. If generics return, this question
  reopens.
- **Q-SYN-4** (Closed 2026-12-19) Attributes use the `#[ … ]` bracket syntax, e.g. `#[align(16)] field: i32`. This keeps attributes visually distinct from intrinsics (which keep `@` prefix) and from ordinary code.
- **Q-SYN-5** (Closed 2026-12-20 by D-SYN-10) Is there a module-level `main`-less form, or must every program
require an explicit main entry point for executable builds; disallow top-level executable statements.
- **Q-SYN-6** (Closed 2026-12-20 by D-SYN-11) Line width: 100 or 80? (Proposal is 100; 80 is a real
column width target; 100 characters as the canonical `va fmt` target width.
- **Q-SYN-7** (Closed 2026-12-19) Are binding keywords required? Yes:
  `const` marks runtime immutable bindings, `comptime const` marks true
  compile-time constants, and `var` marks mutable runtime bindings. Every
  declaration carries its keyword; a bare `name = expr` only reassigns an
  existing `var` (amended 2026-12-29, decisions/0069). `val` was rejected. The old
  `let`/`var` question is superseded because `let` was removed from the
  keyword set.

## Cross-references

- Literals depend on [02 Types](02-types.md) for the meaning of `char`,
  integer widths, and float widths.
- The `defer`, `switch`, and `while`/`for` forms are specified in
  [04 Control flow](04-control-flow.md).
- Attribute syntax is needed by [07 Memory](07-memory.md) (layout) and
  [11 Systems access](11-systems-access.md) (FFI, volatile).
- `@import` as a compiler intrinsic is specified in
  [08 Modules and packages](08-modules-and-packages.md).
- `unsafe` blocks are specified in [11 Systems access](11-systems-access.md)
  (D-SYS-8).
- Contextual `test` blocks are specified in [14 Tooling](14-tooling.md).
