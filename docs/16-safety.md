# 16: Safety

**Status:** Normative safety chapter, expanded under the user rulings of
2026-12-30 recorded in this chapter. The individual `D-SAF-*` statuses below
are preserved from their original decisions; where a 2026-12-30 ruling
supersedes earlier text, the supersession is stated explicitly with its date
instead of silently flipping a status line. Normative rules, implementation
status, and verification evidence are labelled separately throughout, because
they are not the same thing: a rule can be normative while its implementation
is still pending, and the no-UB promise below is **not yet fully met**.

## Scope

What the compiler and standard library guarantee for code that does not opt
out, what is checked at compile time, what panics or returns an error at
runtime, what requires an `unsafe` block, and what is undefined behavior. This
chapter is the single normative statement of that boundary. Other chapters
describe mechanisms (memory, concurrency, systems access, runtime); if another
chapter or decision record contradicts this chapter, the contradiction is a
documentation bug to be reconciled, not a second rule. Known contradictions
found while writing this chapter are listed in the final section.

### How to read this chapter

Every area uses the same three labels:

- **Normative:** the rule programs may rely on and implementations must
  satisfy. "Must" and "must not" in a normative paragraph are requirements.
- **Implementation status:** what the compiler and standard library in this
  repository do today, stated honestly, including "pending", "unverified",
  and "audit pending" where that is the truth.
- **Verification:** the evidence for the status claim, such as a commit, a
  test file, or a code location inspected for this chapter. Absence of
  evidence is stated, not papered over.

A status claim without verification evidence must not be read as landed.

## The governing principle (D-SAF-12)

**Status: Accepted (user-ratified 2026-12-21, decision
[0032](decisions/0032-D-SAF-12-hard-soundness-guarantee.md)); unconditional
zero-UB wording superseded by decision
[0081](decisions/0081-mem-contract-and-safety-wording.md) (2026-12-29);
principle restated as normative by user ruling 2026-12-30.**

**Normative.** Safe VA code must never produce undefined behavior. Every
operation in safe code yields one of exactly three outcomes: a valid result,
a documented error, or a documented panic. Undefined behavior is reachable
only by violating the contract of an `unsafe` operation or by crossing an
explicitly unsafe external boundary (for example an `extern` call whose
foreign side breaks its contract). There is no borrow checker, no garbage
collector, and no ownership-based type system in this model, and none may be
introduced silently as the way a rule below is "implemented"; the mechanisms
are compile-time rejection, runtime checks that panic, error values,
must-consume handles where they exist, private fields, quarantine, and
`unsafe` assertions at the sites the compiler cannot prove.

**Implementation status.** The promise is not yet fully met. The remaining
open items are named in this chapter and collected in "Open items" below:
`verify_ub_free` precondition checking (the token scans run on initial and
optimized IR since 2026-12-31, but a token scan cannot by itself prove every
poison-producing operation is guarded), pointer provenance (blocked pending a design
document), the Send/Sync split (deferred), and the remaining handle and
allocator-copy holes named under "Resource handles" and "Open items".
(The 2026-12-30 overflow ruling is implemented and landed; see D-SAF-2.)
No document, book chapter, or diagnostic may claim the promise is met until
those items close with proof tests.

### Exact guarantee (decision 0081, wording updated 2026-12-30)

Decision 0081 (2026-12-29) stated the guarantee as checked operations plus a
manual allocator contract reachable from safe-looking code. That wording is
superseded in one respect by work landed after it: the invalidation family
(free, destroy, resize, remap, grow, reset, deinit, and the handle operations
named in "Allocation and invalidation" and "Resource handles") is now
`unsafe`-gated, and container growth quarantines replaced buffers instead of
freeing them. The updated exact guarantee is:

Compiler-checked operations (bounds, slicing, checked arithmetic, division,
copy lengths, frame escape, capture classification)
panic or fail to compile instead of invoking undefined behavior. Manual
allocator ownership is a contract, not a proof, but the operations that
invalidate storage now sit behind `unsafe`: double free, use after free,
freeing or resizing with a mismatched allocator, length, or alignment, using
an alias after a successful resize, remap, reset, or deinit, reading
uninitialized memory obtained through `unsafe`, and forged views can corrupt
memory or crash when the assertion at the `unsafe` site is wrong, because
the compiler does not track heap ownership or slice copies. The
`mem.heap.debug` allocator detects some of these mistakes during development; it
does not prevent them or prove a program correct.

**Implementation status.** The unsafe invalidation gate and growth quarantine
landed in commit `16ee4c7` ("feat(mem): unsafe invalidation and growth
quarantine"); the gate itself is the name and receiver-type lists in
`src/hir/typeck/typeck_mem_gate.ml`, and quarantine with retained-memory
reporting is in `stdlib/collections/lib.va`. This still does not make
the no-UB promise met, for the open items above.

## Terminology

**Normative.** Exactly three classifications cover program behavior, plus
one classification for the implementation itself:

- **Undefined behavior (UB):** execution violates a language invariant or
  the contract of an `unsafe` operation or unsafe external boundary. After
  UB the compiler and runtime need not preserve any behavior of the program.
  UB is never the specified outcome of a safe operation.
- **Defined failure:** a specified compile-time diagnostic, a documented
  error value, or a documented panic. Defined failure is part of the
  language semantics: which failure occurs, and what state the program is in
  afterwards, are specified by the relevant section.
- **Unspecified but defined:** more than one outcome is permitted (for
  example evaluation details the language leaves open, or which of two
  permitted results a racing-but-synchronized program observes), and every
  permitted outcome respects all safety guarantees. Unspecified never means
  "may corrupt memory".
- **Compiler defect:** a compiler or standard library bug, including
  emitting invalid or poison-producing IR for a valid safe program, crashing
  on a valid program, or accepting a safe program that then exhibits UB.
  Compiler defects are implementation bugs, not source-language UB, and are
  release-blocking soundness fixes. The former O13 large-frame `llc` crash
  was classified here: a defect to fix or bound with a plain diagnostic,
  never a program error and never UB in the source program. It no longer
  reproduces and is closed with a proof test (see D-SAF-9).

"Safe code" means code outside any `unsafe` block, including calls to safe
library functions. A safe library function may contain `unsafe` internally;
its contract is then part of the safe surface, and a bug in it that lets safe
callers reach UB is a compiler/library defect, not caller UB. "Unsafe code"
means code inside an `unsafe` block. Entering an `unsafe` block does not
suspend checked operations, as specified under D-SAF-6 below.

## Build modes

**Normative.** The four modes are `debug`, `release-safe`, `release-small`,
and `release-fast`. Build modes may change performance, optimization,
debug information, and diagnostics. They must not change the meaning of
plain integer arithmetic, and they must not remove soundness-critical checks
(bounds, slicing, division, shift counts, checked conversions, tag and null
checks, copy lengths, UTF-8 slice boundaries). The only check a mode may
strip is `debug_assert` and debug instrumentation (D-SAF-10, D-SAF-11).
Unchecked behavior requires an explicit per-call-site `unsafe` operation,
never a global flag.

| Mode | Optimization and diagnostics | Soundness checks | `debug_assert` |
| --- | --- | --- | --- |
| `debug` | least optimization, most diagnostics | all retained | active |
| `release-safe` | optimized | all retained | active |
| `release-small` | optimized for size | all retained | active |
| `release-fast` | most optimized | all retained | stripped |

**Implementation status.** Bounds, division, shift, and conversion checks
are retained in `release-fast` today. Plain integer overflow is the known
exception against the 2026-12-30 ruling: the lowering still wraps in
`release-fast` (see D-SAF-2). Any table elsewhere that says `release-fast`
turns bounds checks off or makes overflow wrap contradicts this chapter and
D-SAF-1/D-SAF-10; see "Contradictions in other documents".

## Checks

### D-SAF-1: Bounds checks

**Status: Accepted (amended 2026-12-21; user-ratified 2026-12-21; originally
accepted 2026-12-20).**

**Normative.** Slice, array, string, and vector indexing and slicing are
bounds-checked in all four modes. An out-of-range index or slice bound is a
defined failure: a panic. Checks may be removed only when statically proven
redundant by the compiler, or explicitly bypassed via a per-call `unsafe`
operation such as `@unchecked_index(s, i)`, which is greppable and is UB
when out of range. `mem.copy` requires equal lengths in every mode;
unequal lengths panic (decision 0081). The same rule covers lengths the
library computes from untrusted counts: a count returned by a `Reader` or
`Writer` implementation must be checked against the buffer it describes
before it is used in slicing, offset arithmetic, or totals, and an
over-large count is a defined failure (error or panic), never an overrun.

**Implementation status.** Bounds and copy-length checks are implemented
and were verified panicking in `debug` and `release-fast` in the UB ledger
probes of 2026-12-29. The returned-count rule is enforced at the io
boundary: `Reader.read` and `Writer.write` in `stdlib/io/lib.va`
assert the returned count does not exceed the buffer, so an over-large
count panics before any caller (`read_exact`, `write_all`, `copy_from`,
fmt helpers) can trust it as progress. Host descriptor counts are likewise
validated before use. Whether a lying count should instead be a documented
invalid-data error is a pending ruling; today it is a panic, which is a
defined failure either way.

**Verification.** UB ledger "Closed today, verified" (2026-12-29); decision
0081 item 7 for `mem.copy`; lying Reader and Writer programs panic with
exit 101 in all four modes (`test/e2e/stdlib.t`, commit `b3b529a`).

### D-SAF-2: Integer overflow and arithmetic

**Status: Accepted (2026-12-19). The mode-dependent overflow rule in the
original text ("in `release-fast`, plain operators wrap") is superseded by
user ruling 2026-12-30. The status remains Accepted; the rule below is the
current rule.**

**Normative.** Plain integer arithmetic is checked in all four modes
(`debug`, `release-safe`, `release-small`, `release-fast`):

- `+`, `-`, and `*` on integers panic on overflow in every mode. This
  includes compound assignment forms (`+=`, `-=`, `*=`) and unary negation
  (negating the minimum signed value panics). It includes SIMD vector lanes
  elementwise and integer reductions: every lane operation and every node of
  a reduction that overflows panics, in every mode.
- Wrapping arithmetic exists only through the explicit wrapping operators
  (`+%`, `-%`, `*%`), and saturating arithmetic only through the explicit
  saturating operators (`+|`, `-|`, `*|`). There is no module-level or
  function-level opt-in to implicit wrapping, and no fourth arithmetic
  contract. The existing checked-result operations
  (`math.checked_add`/`checked_sub`/`checked_mul` returning `?i64`) are a
  separate library facility, not a replacement for the checked operators;
  `checked_div`/`checked_rem` would be future library additions of the
  same kind if needed, and neither is part of this ruling.
- Division and remainder (`/`, `%`, `/=`, `%=`) are checked only: a zero
  divisor panics in every mode, and signed minimum divided or remaindered
  by -1 panics in every mode. There are no wrapping or saturating division
  or remainder variants. The same applies lane-wise to vector division and
  remainder.
- Shift counts that are negative or greater than or equal to the bit width
  panic in every mode.
- `@int_cast(x)` panics when the value does not fit the target type, in
  every mode (D-SAF-8). Plain float-to-integer casts are checked
  conversions: out-of-range, infinite, and NaN inputs panic in every mode,
  and in-range values truncate toward zero. An explicit plain
  integer-to-integer narrowing cast wraps by definition (it is the spelled
  truncation operation); `@int_cast` is the checked form. Lossless widening
  coerces.
- Compile-time integer arithmetic follows the same rules as a defined
  failure at compile time: overflow, division by zero, and invalid shifts
  in a constant expression are compile diagnostics, not wrapped constants.
- Allocation size arithmetic in the standard library is checked; overflow
  there is `AllocError.OutOfMemory`, never a wrap and never a panic
  (decision 0081).
- Floating-point arithmetic is not integer arithmetic: overflow produces
  infinity and invalid operations produce NaN as defined results, and only
  conversion to an integer is checked as above. No fast-math flags may be
  emitted (see "IR-level invariant"), so float results must not be
  reassociated into different values by the backend.

The invariant, in the user's words of 2026-12-30: build modes may change
performance and diagnostics, but must not change the meaning of plain
integer arithmetic. Performance work must not weaken `release-fast` checks
to recover speed; wrapping code must say so with wrapping operators.

**Implementation status.** Implemented and landed 2026-12-30 in three
commits: compiler lowering (`9263532`, decision 0091), tests and migration
of code that relied on implicit wrapping (`d6f142f`), and book/docs (this
commit). `checked_binop` in `src/mir/lower_hir/lower_hir_coerce.ml` no
longer has a `release-fast` branch, integer reduction nodes in
`src/codegen/llvm_emit/llvm_emit_ops_vec.ml` are always checked, and
compile-time remainder of the signed minimum by -1 is a compile diagnostic
matching runtime. Division, remainder, shift, and `@int_cast` checks panic
in every mode as before. The remaining mode dependence in the compiler is
optimization level, `debug_assert` stripping, debug info, and diagnostic
severity; no arithmetic semantics are mode-dependent.

**Verification.** Proof program in all four modes (29 cases: scalar and
compound `+ - *`, negation, division/remainder exceptional conditions,
bounds, shifts, `@int_cast`, vector lanes, integer reductions) with
identical panics and results; wrapping, saturating, and
`math.checked_add`/`checked_sub`/`checked_mul` identical in every mode.
Targeted cram and expect tests (`perf_regressions`, `simd`, `cli`,
comptime, codegen) and whole-book example check green at integration.
Float cast closure O12 in commit `fbcae3b` with proof tests in
`test/e2e/intrinsics.t` across modes.

### D-SAF-8: Explicit integer conversion

**Status: Accepted (user-ratified 2026-12-21; originally accepted
2026-12-20; decision
[0033](decisions/0033-D-SAF-8-explicit-int-cast.md)).**

**Normative.** Lossy, narrowing, or sign-changing conversions are explicit.
`@int_cast(x)` is the checked conversion and panics on overflow or
underflow in every mode. Silent truncation requires the explicit plain cast
or wrapping operators, spelled at the call site. This decision is stated
here because D-SAF-2 depends on it; decision 0033 remains its record.

### D-SAF-3: Undefined behavior policy

**Status: Accepted (user-ratified 2026-12-21; originally accepted
2026-12-20). The UB list is updated by the 2026-12-30 rulings and by
decisions 0081, 0085, 0086, 0087, and 0088; the status is unchanged.**

**Normative.** The list of UB is short, explicit, and complete. UB occurs
only from:

- Violating the contract of an `unsafe` operation, including the
  invalidation family (double free, use after free, mismatched allocator,
  length, or alignment, using an alias after a successful resize, remap,
  grow, reset, or deinit, allocating through an allocator whose owner has
  been deinited), forged views built by unsafe view constructors with wrong
  pointer, length, alignment, or validity facts, reading uninitialized
  memory obtained through `unsafe`, raw pointer dereference of an invalid
  pointer, and `@unchecked_index` out of range.
- A data race constructed through `unsafe`, FFI, or shared memory with
  another process. Safe code must not be able to construct a data race
  (decision 0086); a race reachable without `unsafe` is a compiler defect.
- Calling a function through a pointer with an incompatible type, where
  the pointer was forged or obtained across an unsafe boundary.
- Violating the `extern` contract: foreign code unwinding across an extern
  call, retaining pointers beyond the agreed lifetime, freeing VA memory
  with a foreign allocator or the reverse, returning values that violate
  the declared type's validity, or calling back into VA in ways the
  declaration does not permit.
- Inline assembly whose declared operands, clobbers, or memory effects do
  not describe what the assembly actually does.
- Accessing a mutable module global from multiple threads without
  synchronization. Mutable global access itself requires `unsafe` at every
  access site (decision 0086).

`unreachable` being reached is **not** UB; it is an ordinary panic
(D-CTL-8, D-ERR-13), unwinding to the task boundary with `defer` running.
Out-of-bounds access, overflow, division by zero, invalid shifts, failed
checked conversions, null optional unwrap, and invalid UTF-8 slice
boundaries are defined failures (panics), not UB. Null pointer dereference
is prevented by the type system (D-SAF-5). References to lexical frame
memory must not escape their frame in safe code; the tested routes are
rejected at compile time and the untested routes are open items, not
permitted UB.

**Why.** Minimize UB to the absolute minimum. A precise list is testable.
"The compiler may do anything" is a license for optimizer bugs that users
cannot diagnose.

### D-SAF-4: Uninitialized memory

**Status: Rejected (2026-12-19); replaced by D-VAL-5 and D-MEM-8. The
rejection stands; the normative rule below is the replacement.**

**Normative.** There is no `@undefined()` storage in safe code and reading
uninitialized memory is never a safe operation. Every binding is
initialized at creation (zero-initialized by definition where no
initializer is written), and every allocation returned by a safe `mem`
helper is initialized, either zeroed, filled, or copied. Zeroing is only
permitted for zero-valid types (types whose all-zero bytes are a valid
value), enforced at compile time; `@is_zero_valid(T)` exposes the judgment.
Uninitialized allocation exists only behind `unsafe` (the raw allocator
vtable and the `_uninit` helpers, decision 0081), and reading it before
initializing is a contract violation. "Not initialized yet" in safe code is
represented by a `null` optional and checked as such. Struct padding bytes
are not values: safe byte reinterpretation requires no padding
(`slice_as_bytes`) or any-bit-pattern-valid elements (`bytes_as_slice`),
and unchecked forms are `unsafe` (decision 0081). Whether padding may be
read, copied, or compared through unsafe forms, and the exact rules for
zero-sized types, still need a written specification; until then they are
unspecified-but-defined only where no invalid value can be observed, and
any route that observes padding as a typed value in safe code is a defect.

**Implementation status.** Implemented as stated for bindings and safe
helpers; the zero-valid and any-bits gates are in
`src/hir/typeck/typeck_mem_gate.ml`. Padding and zero-sized-type rules are
not yet specified in full.

### D-SAF-5: Null and optional pointers

**Status: Accepted (user-ratified 2026-12-21; originally accepted
2026-12-20), with decision
[0085](decisions/0085-no-pointers-into-optionals.md) (2026-12-29).**

**Normative.** There are no null pointers in safe code. `*T` is never null
and never dangling in safe code. `?*T` is the only way to express absence:
it is `null` or a `*T` value, unwrapping with `.?` panics when absent, and
`null` where a plain `*T` is expected is a compile error. There are no
pointers into optionals, unions, or error unions: address-of a payload
place reached by unwrapping or narrowing, including fields and elements of
the payload, and pointer-receiver method calls on such payloads, are
compile errors in `unsafe` too, because assigning another variant would
leave the pointer reading stale payload storage. Copying the payload out
and taking the address of the copy, and address-of the whole union, remain
legal. `?*T`, `?[*]T`, and `?[*:0]T` use the null niche (one pointer,
address 0 is `null`) at the C boundary; nested `??*T` keeps a tag.

**Verification.** Decision 0085; UB ledger O15 closed 2026-12-29,
representation conformance `26c4a3b`, proof tests in
`test/e2e/optional_pointer.t` across optimize modes.


## Memory, types, pointers, slices, and strings

### Type validity

**Normative.** Every value of a type in safe code satisfies that type's
validity invariant: `bool` is true or false, an enum holds a declared
variant, a union or error union tag matches its payload, a slice pointer
and length describe initialized elements of the element type (or the slice
is empty with a dangling aligned pointer that is never dereferenced), a
`str` is valid UTF-8, a function value points at a function of its type,
and standard library types with private fields (`mem.Allocator`,
`io.Reader`, `io.Writer`, `fs.File`, `process.Child`, `backdrop.Backdrop`
and `OwnedBackdrop`, containers) can only be constructed through their
constructors. Forging a value that violates validity requires `unsafe`:
safe `@bit_cast` is permitted only when both sides are same-size,
any-bit-pattern-valid, and padding-free; `@bit_cast` to `bool`, an enum, a
pointer, a slice, `str`, a function type, or a padded struct requires
`unsafe`, as do raw constructors (`allocator_from_raw`, `reader_from_raw`,
`writer_from_raw`, `slice_from_ptr`, `str_from_bytes_unchecked`, and the
unchecked byte reinterpretations). A value received from an unsafe boundary
(FFI, raw memory, a lying vtable) that violates validity is the boundary's
contract violation, classified under D-SAF-3.

**Implementation status.** The `@bit_cast` gate, private-field migration,
and raw-constructor gates are implemented. Private fields migrated across
stdlib packages in commit `95e9519` (2026-12-29), with per-package commits
such as `1dc3275` (mem), `96592ed` (collections), and `069eeda` (io, fs,
process, backdrop fields). Representation-level forging is gated by the
same visibility: zero-valid, any-bits-valid, and no-padding
classification in `src/hir/typeck/typeck_mem_gate.ml` rejects a struct
type whose fields are not accessible from the classifying module, and
a concrete generic instantiation whose fields are not visible there,
so safe `mem.zeroed`, `mem.alloc_slice`, `mem.create`,
`mem.bytes_as_slice`, `mem.slice_as_bytes`, and `@bit_cast` cannot
forge or inspect a private-field value (a descriptor, a sync token, a
container header) from outside its defining module or package.
Defining-module code, own generics, and plain-data public types still
classify normally. The Backdrop/OwnedBackdrop split landed in
`ea13d3a..6c18c8e`: frame `Backdrop` is rejected at value sinks (return,
field, tuple, container, global, channel, unscoped spawn) by type, and
`OwnedBackdrop` is allocator-backed and must-consume, with recursive
aggregate sink rules.

**Verification.** UB ledger O1 closed `cd3d606` (negative matrix in
`test/e2e/intrinsics.t`), O8 and O9 closures as cited; commits above.
The O8 forge matrix in `test/e2e/private_fields.t` covers zeroing,
byte reinterpretation, safe `@bit_cast`, literals, field mutation,
and raw constructors across the invariant standard library types,
generic instantiations, and a cross-package private type, with
positive controls for defining-module and plain-data types.

### Pointers and provenance

**Normative (interim).** Safe code obtains pointers only from live places
(address-of a binding, field, or element), from safe allocation helpers,
and from checked unwrapping of `?*T`. Dereferencing a raw pointer, pointer
arithmetic on many-pointers, `@ptr_cast`, and `@align_cast` require
`unsafe`. `@const_cast` removes constness from a value's type
(decision 0102): it is safe when the type contains no read-only
slice, because the value is copied and mutating the copy cannot
mutate the original, and it requires `unsafe` when it strips a
`[]const T` to `[]T`, because the result can write through storage
that was promised read-only and the programmer asserts that storage
really is writable. Safe code therefore still cannot write through
a read-only view. A pointer used in safe code must be non-null, aligned for its
type, and pointing at initialized storage of that type for the whole time
it is dereferenced; unaligned access requires the explicit
`@unaligned_load`/`@unaligned_store` forms or a packed field. Taking a
mutable pointer or mutable slice of a `const` place is a compile error
(see "Const"). Pointers into optional, union, and error-union payloads are
forbidden outright (D-SAF-5).

**Implementation status: pointer provenance is blocked pending a design
document.** VA does not yet have a formal provenance model covering pointer
creation, derivation, arithmetic range, comparison, subtraction,
integer-to-pointer conversion, invalidation, and dereference. The current
`@bit_cast` and `@ptr_cast` restrictions, escape analysis, and invalidation
gates are a foundation, not a provenance definition, and this chapter does
not invent one. No implementation of a provenance model is authorized
until a full design draft is ruled on. Until then, any safe program that
manufactures a pointer the compiler cannot account for is a defect to close
by gating or rejection, and integer-to-pointer conversion remains an
`unsafe` assertion that the resulting pointer satisfies the interim rules
above.

### Frame escape

**Normative.** A value containing a reference to lexical frame storage
(frame slice, frame pointer, frame `Backdrop`, an allocator whose context
is frame storage, a closure capturing frame places, and aggregates
containing any of these, recursively) must not be stored anywhere whose
lifetime may exceed the frame: not returned, not stored in a global, heap
container, map value, or heap object field, not sent to another thread or
channel, not captured by a detached child, and not materialized at compile
time into a longer-lived value. Rejection is conservative: if the compiler
cannot prove the store dies with the frame, it rejects. There is no
lifetime inference and no borrow checker; the rule is a sink rule on
frame-reference-containing values.

**Implementation status.** The escape inventory is complete as of
2026-12-30: every route below has a proof program in-tree, in
`test/test_mir_escape.ml` (in-memory routes) or
`test/e2e/escape_inventory.t` (heap, channel, and runtime routes).
Rejected with E0510: direct return; return inside tuple, struct,
nested aggregate, array, optional, error union, general union, enum
payload, and switch payload; generic identity and generic method
results; type-function-produced wrappers; closure-capture return and
closure stored in an aggregate or a global; escape through
out-parameter pointers, including a store into a local destination
that is then returned; module global stores, directly and through a
helper; `defer` and `errdefer` bodies storing outward, and a defer
body pushing a frame slice into a returned container; heap container
elements (`List` push, append, and set), `Map` values, and heap
object fields through `mem.create_init`, `mem.alloc_slice_init`,
`mem.dupe` of reference-carrying elements, and `mem.copy` into a heap
slice, in each case by tainting the container so returning it is
rejected while using it inside the frame stays legal; a slice
allocated from a frame fixed allocator; returning a fixed allocator;
returning `io.slice_reader` / `io.fixed_writer` views of a frame
buffer; casts of a frame slice; and compile-time-materialized values
containing frame references. Rejected by capture classification
(E0514): unscoped spawn capture and argument, a scope child returning
a parent-frame slice through `join()`, and a detached scope child
holding a `var` capture. A detached scope child holding a `const`
capture is sound, not rejected: detach inside `thread.scope` does not
unregister the child, and the scope joins it before exit, which the
inventory proves at runtime. Rejected by channel classification
(E0515): channel send of a frame slice, directly and through a
helper, because a channel element type containing a slice is not
admitted at all.
`io.BufReader.on_buf` does not exist yet; when it lands it must
inherit the escape summary, with the return program as its proof
test.

The inventory found and closed real holes, all in summary
propagation: summaries were keyed by name with the generic
instantiation suffix stripped, so every `List` method shared one
summary and a user function named `dupe` inherited the `mem`
summary; the four summaries were computed in separate capped
fixpoints, so deep call chains and flows through a call result into
an out-parameter or a global were under-approximated; a store into a
local container did not taint it, so heap container elements, map
values, and out-parameter stores escaped by returning the container;
allocation helpers were special-cased to a fresh result, so
`create_init` of a frame-carrying value and slices allocated from a
frame fixed allocator escaped; and casts dropped provenance.
Summaries are now keyed by full function name, computed together to
a fixpoint, and a store through a local destination taints its
origin slot and every alias of it.

**Verification.** UB ledger use-after-return inventory (2026-12-29);
proof programs in `test/test_mir_escape.ml` and
`test/e2e/escape_inventory.t`; E0510 in `src/base/diagnostic.ml`.

### Slices

**Normative.** A slice `[]T` is a pointer and a length describing
initialized elements; `[]const T` is a read-only view that cannot be
written through, and a mutable slice converts to it implicitly. Indexing
and sub-slicing are bounds-checked in every mode (D-SAF-1). A sub-slice is
a borrowed view, not an owning allocation: it must not be freed, resized,
or remapped as if it owned the storage, and it dies when its owner
invalidates the storage under the invalidation rules below. Empty slices
carry a dangling aligned pointer, are never null, and are never passed to
an allocator free or remap slot. Copying between slices (`mem.copy`) is
overlap-safe and panics on unequal lengths in every mode. The distinction
between an owning allocation result and a borrowed view is currently a
documentation and contract distinction, not a type distinction; giving it
a library-level form without ownership types is open design work affecting
the `mem` API, and until it lands the invalidation assertion at the
`unsafe` site covers the difference.

**Implementation status.** Implemented as stated, except the
owning-versus-borrowed type distinction, which does not exist. Slicing a
`const` place yields `[]const T` (O3, below). Writing through a
read-only view is rejected at any step of the place, not only the
element itself: `view[0].field`, nested fields, and a nested field of
a `const` local or global value are all E0307, while a pointer step
stops the check because taking a mutable pointer to a `const` place
already requires `unsafe`. `Map.entries()` returns
`[]const Entry(K, V)` under this rule (user ruling 2026-12-30), so
map slots cannot be forged through the iteration view;
`List.view()` stays mutable `[]T`. Constness is not lifetime: an
entries view aliases map storage until growth quarantines the old
buffer, after which it is stale but valid until the unsafe
`deinit()`, whose assertion covers retained views. A view taken
after `deinit()` is empty. Tests: whole-slot and field writes,
iteration, retained view across growth, and the `deinit` gate in
`test/e2e/stdlib.t`; iteration in the collections package tests;
const-place writes in `test/test_hir_types.ml`.

### Strings and UTF-8

**Normative.** A `str` is always valid UTF-8. Slicing a `str` panics
unless both bounds are character boundaries (an empty slice inside a
multi-byte character also panics). Checked bytes-to-`str` conversion
validates UTF-8 and reports failure as a defined failure; the unchecked
form requires `unsafe` and asserts validity. `String` cannot be made
invalid through its public API: its byte storage is private, and
`as_str()` therefore always yields valid UTF-8. Operating-system strings
(arguments, environment, working directory) are validated before they
become `str` values; invalid UTF-8 from the OS is a defined failure, not
an invalid `str`.

**Implementation status.** `String.as_bytes()` returns a read-only
`[]const u8` view, so safe code cannot write invalid UTF-8 into the
storage, and `String.on_buf`, whose caller keeps a mutable alias to the
buffer, requires `unsafe` with the alias assertion stated in its
diagnostic.

**Verification.** UB ledger O2 closed `a75656b` (MIR `Utf8_boundary_check`,
mid-character slices panic in every mode, `test/e2e/intrinsics.t`);
`os.arg`/`env`/`cwd` UTF-8 validation fixed 2026-12-29; `String` private
fields in the `95e9519` migration; read-only byte view and `on_buf` gate
with rejection tests in `test/e2e/stdlib.t` (commit `6df773d`).

### Initialization and const

**Normative.** Bindings are initialized at creation (D-SAF-4); definite
initialization and must-consume linearity are compile-time checks, and
discarding a must-consume value or using a copy after the original was
consumed is a compile error. Discarding an error-union result as a bare
statement is a compile error (E0310); `_ = expr` is the explicit discard,
and it does not excuse discarding a must-consume value. A `const` binding,
field, or global cannot be mutated through any alias safe code can obtain:
slicing or indexing a `const` place yields `[]const T`, writing through it
is a compile error (E0307), and taking a mutable pointer to a `const` value
is a compile error until a read-only pointer type exists. Mutable module
globals are accessible only inside `unsafe`, at every access site including
inside named functions a spawned child calls, so indirect calls cannot
launder a global access into safe code (decision 0086). Global
initialization order and its interaction with threads still need a written
specification; until then, a global whose initializer can race with another
thread's access must not be expressible in safe code, and any such route is
a defect.

**Verification.** UB ledger O3 closed `5a70ef6` (const array, struct-field,
and global slices are `[]const T`), O14 closed `2e73da9` (E0310);
must-consume E0501/E0502 verified in the ledger.

## Allocation and invalidation

**Normative.** Allocation is explicit: a `mem.Allocator`, a caller-provided
buffer, or frame storage. There is no global default allocator and no
hidden allocation. The allocator vtable (context pointer plus `alloc`,
`resize`, `remap`, `free`) is private; calling a vtable field directly,
building an allocator from raw parts, and the raw dispatch helpers require
`unsafe`, because raw allocation returns uninitialized memory. Safe helpers
initialize what they return (D-SAF-4). Alignment arguments must be powers of
two; bad alignment is `AllocError.InvalidAlignment` from allocation,
`false` from resize, and `null` from remap. Size overflow is
`AllocError.OutOfMemory`. Allocation failure is an error value, never a
panic and never a null slice.

Invalidation is the unsafe contract. The following operations require an
`unsafe` block, and the block asserts unique owning provenance through the
matching allocator, with matching length and alignment, and that no alias
taken beforehand (copy, sub-slice, interior pointer, view in a struct,
container, closure, or another thread) is used afterwards:

- `mem.free_slice`, `mem.destroy`, `mem.free_str`, and the raw byte forms.
- Successful `mem.resize_slice`, `mem.remap_slice`, `mem.grow_slice` and
  their `_init` forms. After success the old slice value must not be used
  again; use the returned slice. After failure (`null` or error) the
  original allocation is still valid and owned, unchanged.
- Owner reset and deinit: arena `reset`/`reset_free`/`deinit`, fixed
  `reset`, GPA and debug allocator `deinit`, and container `deinit` for
  `List`, `Map`, and `String`. Allocating through an allocator copy after
  its owner has been reset or deinited, and using any allocation the owner
  released, are violations of the same assertion. The concrete allocator
  state must outlive every allocation and every copy of the `Allocator`
  value.

The handle operations in "Resource handles" (`File.close`,
`Child.kill`, `process.wait`) are not in this family. Their
descriptor and pid fields are private and must-consume checking
enforces exactly one consuming use, so there is no unverifiable
contract for an `unsafe` block to assert and the calls are safe.

Container growth is the exception that stays safe: when `List`, `Map`, or
`String` growth replaces its buffer, the old buffer is quarantined,
retained until `deinit`, so a view taken before growth remains valid memory
with stale contents instead of dangling. The cost is retained memory,
reported by `retained_bytes()`; making quarantine a shared mechanism with
uniform statistics across containers, rather than per-container policy, is
open design work. Gating `push` itself is rejected: it is the main
operation and growth is data-dependent. `deinit` remains unsafe-gated, and
views die at `deinit` under its assertion.

A wrong invalidation assertion is UB at the `unsafe` site (D-SAF-3). The
compiler cannot verify provenance, aliasing, or foreign retention, and
stale-pointer detection after reuse is not reliably possible without a
representation change, so no runtime reference counting or generational
tracking is introduced to close this family. The debug allocator detects
some violations (double free, foreign free, mismatch, leaks) during
development; detection is not prevention or proof.

**Implementation status.** Implemented: the gate lists in
`src/hir/typeck/typeck_mem_gate.ml` cover the `mem` invalidation functions,
the heap and testing owner reset/deinit methods, container deinit
(including the instantiated generic names), all as E0400 outside
`unsafe`; `fs.File.close`, `process.Child.kill`, and `process.wait`
are not gated, for the reason given above. Quarantine and
`retained_bytes()` are in `stdlib/collections/lib.va`. Allocator
owners (`mem.heap.Gpa`, `mem.heap.Fixed`, `mem.heap.Arena`,
`mem.heap.DebugAllocator`, `testing.FailingAllocator`) are move-only
must-consume values: transfer moves the deinit obligation, the
erased `mem.Allocator` view stays copyable, taking a view pins an
inline owner to its binding (E0519 on a later move, because the
view points at that slot), `deinit()` consumes, reset borrows,
deferred and errdeferred finishes capture the owner by reference
and finish its current state, and a zero owner is defined (no
obligation and out-of-memory views for Fixed, Arena, Debug, and
Failing; a named panic for Gpa). Owners are rejected as container
elements and sync payloads (E0517), in heap slice and pointer
storage (E0518), and, except for a Gpa moved once or shared
through `mem.ThreadSafeAllocator` views, across thread boundaries
(E0514). Spawn-failure cleanup deinits a moved-in owner. Not
implemented: must-consume allocation handles for individual
allocations (decision 0081 item 10 remains open), the
owning-versus-borrowed allocation view distinction, and shared
quarantine statistics. What remains contractual is exactly the
unsafe assertion at reset and deinit: the compiler cannot check
that no view, view copy, container holding a view, allocation, or
caller buffer alias derived from the owner is used after that
point, on any thread, and container teardown order against the
owner is the programmer's assertion. That must be documented at
reset/deinit sites rather than claimed checked.

**Verification.** Commit `16ee4c7`; UB ledger O4 to O7 triggers and closing
mechanisms (2026-12-29); decision 0081 items 2, 3, 5, 6, 10; GPA copy
sharing test in the heap package and copied-GPA scope-capture program in
`test/e2e/race.t` (commit `08c9af9`).

## Concurrency and data races

**Normative.** Safe code cannot construct a data race. A data race is two
concurrent accesses to the same memory location, at least one a write,
with no happens-before ordering between them. A value may cross a thread
boundary in safe code (spawn arguments and captures, scope-child captures,
join results, channel elements, `Mutex`/`RwLock`/`OnceValue` payloads,
`Frozen` contents) only if every byte reachable from it is copied with no
mutable storage behind it, immutable static data, transferred once under
must-consume, or internally synchronized. Classification is structural
over the type, private fields count, generic instantiations classify per
instantiation, and a potential race in safe code is a compile error
(E0514) naming a fix. In particular, mutable slices, slices generally
(including `[]const`), pointers (including `?*T`), non-static `str`,
containers, `io.Reader`/`Writer`, frame `Backdrop` outside scope children,
single-threaded allocator owners (Fixed, Arena, DebugAllocator, FailingAllocator; a Gpa owner moves once and sharing goes through ThreadSafeAllocator views), the erased
`mem.Allocator` (its thread-safety class is not in the type; concrete
thread-safe allocator types and `mem.ThreadSafeAllocator` do cross), and
function values whose captures the compiler cannot see (arriving through a
parameter or field) do not cross. A named function, or a closure literal
whose captures classify, may cross. There is no parent-write check: the
capture itself is illegal when it could race, whether the child reads or
writes, because a root-tracking check cannot account for aliases.

Spawn failure cleanup (decision
[0099](decisions/0099-spawn-failure-cleanup.md)). Spawn has no error
channel and never hands moved-in handles back. If starting the child
fails, generated per-spawn-site cleanup in the parent finishes every
must-consume argument and capture exactly once, arguments first and
then captures, before `spawn` returns; `join()` then reports the
failure as a panic-tagged result. Files and streams are closed with
the close error discarded, a child process is killed with SIGKILL
and reaped, a join handle is detached, a cancel source is closed, an
owned backdrop is released, and a sync handle is finished with its
own `deinit`. A function value whose captures are not visible at the
spawn site is rejected, including inside `unsafe`, because cleanup
cannot finish captures it cannot see. Resource handles still cannot
be returned from a child, queued in a channel or synchronization
payload, shared across `parallel_chunks` workers, or moved under a
slice or pointer, because no generated finish preserves the
obligation on those routes.

Shared mutable state is expressible through `sync`: concrete atomic types
with explicit `sync.Ordering` (`relaxed`, `acquire`, `release`, `acq_rel`,
`seq_cst`) written as a variant at the call site and validated at compile
time (invalid orderings for the operation, and orderings passed through a
variable, are compile errors), `sync.fence`, `Mutex(T)`, `RwLock(T)`,
`Frozen(T)`, bounded and unbounded channels, `BytesChannel`, `Once`,
`OnceValue(T)`, `Semaphore`, `WaitGroup`, and `Condvar`. Sync handles are
must-consume with `share()` as the only way to obtain another handle;
callback access (`with`, `read`, `write`, `Frozen.read`) hands the callback
a place or view that cannot escape. Each `fmt.println` and `fmt.eprintln`
call is one synchronized unit, newline included, with arguments evaluated
before the output lock is taken; `fmt.print`, `fmt.eprint`, and general
`io.Writer` output are not synchronized. `thread.parallel_chunks` is the
safe data-parallel form: read-only input, disjoint output chunks,
overlap and unequal lengths panic before any worker starts, and the worker
follows the capture rule.

Memory model summary. Atomic operations are single atomic accesses at
natural alignment; they do not tear and do not race with each other.
`relaxed` operations give atomicity without ordering other accesses.
`acquire` loads and `release` stores, and the acquire/release halves of
read-modify-write operations and fences, establish happens-before edges
between the releasing and acquiring threads, so non-atomic accesses ordered
before a release are visible after the matching acquire. `seq_cst`
operations additionally participate in a single total order consistent with
program order. Mutex unlock/lock, channel send/receive, `Once` completion,
thread spawn, and join establish happens-before edges in the same sense.
Non-atomic accesses that are not ordered by such edges and conflict are a
data race as defined above. This summary is the contract programs may rely
on; a full formal memory model document is still owed, and until it exists
no stronger ordering claim (for example about relaxed-operation
reordering beyond the above) may be made in docs or relied on in the
standard library.

**Implementation status.** Capture classification (decision
[0086](decisions/0086-data-race-classification.md)), atomics, synchronized
`println`/`eprintln`, and `parallel_chunks` (decision
[0087](decisions/0087-atomics-println-parallel-chunks.md)), and the sync
primitive set (decision
[0088](decisions/0088-sync-primitives.md)) are implemented; sync landed in
commit `4ff87d9` and the println lock in `7894551`. The Send/Sync split is
**deferred**: decision 0086's single thread-shareable classification
remains authoritative, and splitting it into sendable versus shareable
classifications requires a compatibility matrix showing which
currently-rejected programs become legal and which currently-legal
programs become rejected, ruled on before code. Non-Linux targets are
unverified for the futex wait path (decision 0088); macOS kqueue terminal
wake and Windows/WASI wake behavior are unverified (see
[known issues](known-issues.md)), and a blocked call there may not wake
until it completes on its own. That is an availability limit, not a
soundness claim, and those platforms must be marked unverified wherever
cancellation or wake behavior is described.

**Verification.** Decisions 0086, 0087, 0088, 0099; `test/e2e/race.t`
(capture classification), `test/e2e/sync.t` (exact counter,
close/drain, frozen isolation, escape rejection),
`test/e2e/spawn_cleanup.t` (forced clone failure through the
debug-only `VA_SPAWN_FAIL_AFTER` hook: descriptor reuse after file,
capture, holder, and stream cleanup, child pid gone after kill and
reap, closed channel after sender cleanup, receiver deinit, backdrop
done after cancel source cleanup, join handle detach, and the
retained return, channel, slice, parallel, and unknown-capture
rejections); commits `4ff87d9`, `7894551`.


## Resource handles

**Normative (user ruling 2026-12-30).** Operating-system handles
(`fs.File`, `process.Child`, and equivalents) have private descriptor
fields; forging a descriptor or pid in safe code is impossible. Close and
wait consume the handle: `close`, `wait`, and their equivalents consume
the handle regardless of whether the underlying OS operation succeeds. If
the OS operation errors, the error is returned and the handle is not
restored; there is no retry with the same handle, because on some
platforms the descriptor state after a failed close is ambiguous (the
descriptor may already be released and its number reused), and platform
descriptor differences must not expose ambiguous ownership to VA programs.
After consumption, any copy of the handle is dead: using it to read, write,
close again, wait again, or signal is a compile error. Handles are
must-consume types, so the compiler enforces consumption, and close,
kill, and wait are safe code with no `unsafe` site: `unsafe` is only
for a contract the compiler cannot verify, and private descriptor
fields plus must-consume checking leave no such contract here.
Forging a descriptor or pid stays impossible in safe and unsafe code
alike, because the fields are private and there is no raw
constructor. The child is consumed when it is successfully reaped,
not when a wait is attempted. Backdrop cancellation or deadline
during `wait` does not reap the child and does not consume the
handle: the handle is handed back inside the wait outcome and stays
waitable, and an interrupted wait preserves ownership, with a wait
interrupted by a signal retried inside the runtime rather than
abandoning the child. Only a wait that reaches the operating system
and completes or errors consumes.

**Implementation status.** Implemented: `fs.File`, `fs.FileReader`,
`fs.FileWriter`, and `process.Child` are must-consume handles with
private descriptor fields. `file.reader()` and `file.writer()` borrow
the `File` and duplicate its descriptor, so each stream owns a
separate descriptor over the same open file description: offset,
file status flags, and access mode are shared, close-on-exec is set
on the duplicate atomically with a minimum descriptor of 3 on Linux,
and closing either handle does not close the other. Construction is
fallible, every duplication failure is `FsError.Other`, the original
is untouched on failure, and there is no fallible step after a
successful duplication. There is no safe conversion from a stream to
the erased `io.Reader` or `io.Writer`. Copy-then-use, double close,
double wait, and forgotten handles are compile errors. `File`,
`FileReader`, `FileWriter`, and `Child` cross threads by spawn
argument and by spawn or scope capture, with generated spawn
failure cleanup preserving the finishing obligation (decision
0099). Child return, channel and synchronization payload storage,
`parallel_chunks` elements and captures, must-consume handles under
a slice or pointer, retained optional or error-union bindings, and
heap slice or pointer storage of those handles are rejected,
including inside `unsafe`, because no generated finish preserves
the obligation on those routes. One boundary is stated plainly:
when a sync receiver is finished by cleanup and no `deinit`
instantiation for its type exists in the program, the runtime
fallback drops the receiver without dropping queued payload values;
the normal path calls the handle's own `deinit`, which drops them.
Queued must-consume payloads remain container ownership work. Borrow operations (read, write, seek, size, descriptor
and pid access, stream construction, kill) do not consume. Close and wait consume regardless of OS success or error, and
the error is returned without restoring the handle. `process.wait`
returns a `WaitOutcome` (`Exited`, `Cancelled`, `DeadlineExceeded`), with
the latter two handing the `Child` back. Close, kill, and wait compile
in safe code with no `unsafe` block. A wait interrupted by a signal
(EINTR) is retried inside the runtime, in both the Linux cancellable
wait loop, which rechecks the backdrop before retrying, and the
blocking wait helper, so an interrupted wait never abandons the
child; the retry sits below the exit-status decoding, so a child
killed by signal 4 still reports `Exited` with code -4 and is not
mistaken for an interruption. A stream close is a single close
operation with no retry, including after interruption, and consumes
the stream on error. Remaining holes, stated plainly:
must-consume element types in the containers
named under the E0517 rule are rejected at formation, while full
container ownership semantics are proposed future behavior, not
implemented; non-Linux duplication returns `FsError.Other` and
macOS, FreeBSD, Windows, and WASI stream behavior is unverified or
unsupported; descriptor inheritance across spawn beyond the
close-on-exec behavior of `File` and its duplicates is not
separately audited.

**Verification.** Rejection tests for double close, copy-then-close-both,
forgotten file, forged `File` and `Child` (in safe code and inside
`unsafe`), double wait, and kill after wait, plus a run test closing,
killing, and waiting in safe code and reaping a signal-4 death as
`Exited` -4, in `test/e2e/stdlib.t`; thread-crossing and storage
rejection with positive extraction in `test/e2e/handle_storage.t`;
spawn argument and capture admission with forced-failure cleanup
proof in `test/e2e/spawn_cleanup.t`;
owning-stream proof tests in `test/e2e/file_streams.t`, runtime cases
included, passing 2026-12-30 after the hosted-handle union ABI and
error-union equality fixes across package re-exports; commits
`9c5bc60`, `148726d`, `6b46282`. UB ledger O11 triggers (double
close, forged `File{fd: 1}`, wait/kill twice) are compile errors or
consumed-handle errors under this implementation. The stale stream
view route is removed by construction and verified at runtime, so
O11 is closed. The overall no-UB promise is still not met.

## Errors, panics, and assertions

**Normative.** Errors are values (error unions); fallible allocation and
I/O return them and never panic for ordinary failure. A panic is a defined
failure for a broken invariant or a failed checked operation: it unwinds
only to the enclosing task boundary, running active `defer` blocks in LIFO
order, and is observed across `join()` as a panic-tagged result. There is
no `recover()`. A panic reaching `main`, or in an unjoined task, prints a
diagnostic and exits with code 101. Unwinding across an `extern` boundary
is forbidden in both directions: foreign code must not unwind into VA
frames, and VA functions exported across the boundary install a
panic-to-abort barrier (diagnostic, exit 101) instead of unwinding into
foreign frames. `unreachable` is an ordinary panic under the same rules.
Checked operations panic identically inside and outside `unsafe` blocks
(D-SAF-6). `assert` is active in every mode including `release-fast`;
`debug_assert` is stripped in `release-fast` and must never guard memory
safety, bounds, UTF-8 validity, or a public API contract (D-SAF-11).
Panic unwinding through an unsafe operation must leave the program in the
state that operation's contract specifies for failure; an unsafe operation
whose contract does not specify its panic state does not meet the contract
standard below.

### D-SAF-10: `release-fast` retains soundness-critical checks

**Status: Accepted (user-ratified 2026-12-21; originally accepted
2026-12-20; decision
[0035](decisions/0035-D-SAF-10-release-fast-soundness-checks.md)).**

**Normative.** `release-fast` strips `debug_assert` and debug
instrumentation and retains bounds, tag and null, division, shift,
overflow (per D-SAF-2 as superseded 2026-12-30), and `@int_cast` checks
unless statically proven redundant. Unchecked operations are explicit
per-call-site `unsafe`, never a global flag. Decision 0035 remains the
record; its check list is read together with D-SAF-2's current rule.

### D-SAF-11: Undisableable `assert` versus `debug_assert`

**Status: Accepted (user-ratified 2026-12-21; originally accepted
2026-12-20; decision
[0036](decisions/0036-D-SAF-11-undisableable-std-assert.md)).**

**Normative.** As stated under "Errors, panics, and assertions" above:
`assert` in all modes, `debug_assert` stripped in `release-fast`,
soundness guards always `assert`.

**Implementation status.** `__va_debug_assert` lowers to a no-op body in
`release-fast` (`src/codegen/llvm_emit/llvm_emit_runtime.ml`), while
`assert` keeps its check. Verified by reading the code for this chapter.

## FFI and systems boundary

**Normative.** Declaring an `extern` function is safe; calling it requires
`unsafe`, and the call asserts the whole foreign contract: argument
validity and lifetimes, retention (foreign code must not keep pointers
beyond the agreed scope), ownership and matching free functions for memory
crossing the boundary, thread-safety and reentrancy, no unwinding across
the call, and return values satisfying the declared type's validity
(including UTF-8 for `str`, variant validity for enums, and the null niche
for `?*T` forms). The no-UB guarantee does not extend across the boundary;
a foreign violation is UB at the boundary (D-SAF-3), and the compiler's
obligation is to make every boundary greppable and to validate what it can
at compile time (calling convention support, layout of `#[c]` types,
rejection of types with no C representation such as vectors). Callbacks
use `extern "c"` function types, and a panic inside a VA callback ends the
process through the panic-to-abort barrier rather than unwinding into
foreign frames. Inline assembly requires `unsafe`; its declared operands,
clobbers, and memory effects must describe the assembly exactly, it must
not modify the stack pointer or switch stacks outside the runtime, and a
block for the wrong architecture is a compile error. Volatile access is
through `@volatile_load`/`@volatile_store` intrinsics under the same
pointer-validity contract as raw dereference; a full volatile and
memory-mapping lifetime specification is still owed, and until it exists
volatile and mapped-memory uses are unsafe-boundary code whose contracts
must be written at the site. There is no libc by default; hosted OS access
goes through the platform layer, and memory returned by C is freed by its
matching C function.

**Implementation status.** Extern calls, asm, raw pointer dereference,
mutable globals, and unchecked conversions are unsafe-gated (verified in
the UB ledger gate probes). Vectors are rejected at the C boundary
(commit `884b119`). C interop in both directions, including VA as a
C-callable library, is design-stage beyond the current extern surface;
volatile, inline-asm contract details, and memory-mapping lifetime are
among the additional definition areas still to specify.

## Stack exhaustion

### D-SAF-9: Stack overflow checks via stack probes

**Status: Accepted (user-ratified 2026-12-21; originally accepted
2026-12-20; decision
[0034](decisions/0034-D-SAF-9-stack-overflow-checks.md)).**

**Normative.** Functions emit stack probes (`probe-stack`) on hosted
targets so a large frame cannot jump past the guard page into adjacent
memory. Stack exhaustion is a defined failure, not corruption: deep
recursion panics cleanly (exit 101) rather than segfaulting into adjacent
memory. `defer` execution is **not** guaranteed on stack exhaustion: the
panic may be delivered with too little stack to run cleanup, so programs
must not rely on `defer` for correctness-critical release of external
resources across unbounded recursion. A valid program must never crash the
compiler: a frame too large for the backend is either compiled or rejected
with a plain frame-size diagnostic.

**Implementation status.** Probes are emitted (`"probe-stack"="inline-asm"`
in `src/codegen/llvm_emit/llvm_emit_fn.ml`) and deep recursion with 8 KiB
frames panics cleanly on the main thread and on a spawned thread (UB
ledger O13 probes, 2026-12-29). The former O13 defect, a 64 KiB stack
array and a 256 KiB frame array crashing `llc` at compile time
(SelectionDAG, probe-stack interaction), no longer reproduces: both
programs compile and run in all four modes, writing both ends of the
array so the whole frame stays live. The regression proof is
`test/e2e/large_frame.t`, and the [known issues](known-issues.md) entry
was removed on closure (2026-12-30). Whether the crash was fixed
incidentally by later codegen work or was specific to the earlier
toolchain state is not established; the proof test is what keeps it
closed, and a recurrence on any supported toolchain reopens it. Wasm is excluded from the probe guarantee
as currently emitted, and freestanding targets without guard pages need
the opt-in explicit checks of decision 0034; neither is verified here.

## IR-level invariant

**Normative.** The backend must not introduce UB that the source program
does not contain. Lowering must never emit LLVM `unreachable`, `poison`,
`undef`, `nsw`, `nuw`, or fast-math flags. More generally, no
poison-producing LLVM operation may be emitted without its preconditions
established by a preceding check or by construction: no unguarded
`fptosi`/`fptoui` on possibly out-of-range or NaN inputs, no `sdiv`/`srem`
with a possibly zero divisor or minimum/-1 pair, no shift with a possibly
out-of-range count, no inbounds pointer arithmetic that can leave the
allocation, no load or store claiming alignment the pointer may not have,
and no `noalias` claim the calling convention does not actually guarantee.
Checked operations lower to explicit checks branching to the panic path.
The internal calling convention (decision
[0090](decisions/0090-internal-calling-convention.md)) is part of this
invariant: aggregates over 16 bytes travel as `ptr noalias readonly` to a
caller-owned snapshot copy and large results through a caller `sret` slot,
so a parameter holds its call-time value at every size and no callee write
can alias a caller's variable; the C boundary is unchanged. Copy elision
and scalarization are future optimizations that must preserve the snapshot
semantics and are not claimed today. Every emitted module must pass LLVM
verification, and `verify_ub_free` must run on every compilation test and
on optimized IR, not only on initial IR.

**Implementation status.** Two token scans exist
(`src/codegen/verify_ub_free.ml`, matched on token boundaries with string
contents stripped). The strict scan runs on every module VA emits, in
every build, run, test, bench, and dump compilation, and rejects
`poison`, `undef`, `nsw`, `nuw`, `unreachable`, and every fast-math flag
including the `allow-*` spellings. The optimized scan runs on the IR
after LLVM's `opt` pipeline, before `llc`, on every build and assembly
dump. It rejects the tokens whose introduction would change observable
semantics (`contract`, `reassoc`, `arcp`, `afn`, `nsz`, `fast`, the
`allow-*` spellings) and `poison`/`undef`/`unreachable` outside the
refinement idioms `opt` writes. Tokens `opt` introduces only as proven
refinements are allowed there: `nsw`/`nuw` where it proved no overflow,
`nnan`/`ninf` where it proved no NaN or infinity reaches the operation,
`poison` in vector-splat, aggregate-building, and phi idioms and for dead
arguments, and `unreachable` after a call it proved never returns. A
strict scan of optimized IR would reject every real program: measured
2026-12-31, all 49 compilable bench programs contain optimizer-introduced
`nsw`, `nuw`, `poison`, and `unreachable` after `default<O3>`. `va check`
is typecheck-only and scans only under `VA_VERIFY_UB_FREE=1`, which emits
each target's IR and runs the strict scan at codegen cost per target.
Negative tests for both tiers live in `test/test_codegen.ml`, the fuzz
corpus asserts the strict scan, and `test/e2e/verify_ub_free.t` covers
the pipeline in all four modes. What remains open is the semantic half:
a token scan cannot by itself prove the precondition rule above (an
unguarded `fptosi` contains no forbidden token; that is how O12 shipped).
Closing that needs lowering-site assertions or an IR analysis, unit
tests for the compiler itself, fuzzing, and differential testing across
modes. The float-to-int path itself was fixed in `fbcae3b` to use the
checked conversion with no bare `fptosi`.

## The unsafe boundary and contract standard

### D-SAF-6: The unsafe boundary

**Status: Accepted (2026-12-19); `unsafe` is a block (D-SYS-8). The
contract standard below is added by user ruling 2026-12-30; the status is
unchanged.**

**Normative.** `unsafe { ... }` marks a block whose contents are audited
as a unit, and a codebase can be audited by grepping for `unsafe`. The
boundary includes, at minimum: raw pointer dereference and many-pointer
indexing, `@ptr_cast`, `@align_cast`, `@unchecked_index`, `@bit_cast` to
validity-bearing types, inline asm, `extern` calls, mutable global access,
direct allocator vtable field calls and raw allocator dispatch, raw
construction (`allocator_from_raw`, `reader_from_raw`, `writer_from_raw`,
`thread_safe_allocator_unchecked`), uninitialized allocation, forged view
constructors and unchecked byte reinterpretations, the invalidation family,
and the resource-handle operations. The list in code is the gate lists in
`src/hir/typeck/typeck_mem_gate.ml` and the intrinsic gates in the
typechecker; adding a dangerous operation without gating it is a defect.

Entering an `unsafe` block does not suspend checked operations. Bounds
checks, slicing checks, division and remainder checks, shift checks,
checked arithmetic, `@int_cast`, UTF-8 boundary checks, tag and null
checks, and copy-length checks keep panicking inside `unsafe` exactly as
outside. Only the explicitly unsafe-contract operations rely on caller
invariants. An `unsafe` block is not a region where "the guarantees are
suspended"; it is a region where named operations may rely on assertions
the programmer states and the compiler cannot prove.

**Contract standard.** Every unsafe operation, whether a compiler intrinsic
or a library function requiring `unsafe`, must document all of the
following, in its doc comment or its design record:

| Aspect | What must be stated |
| --- | --- |
| Preconditions | What the caller must guarantee before the call, in checkable terms |
| Postconditions | What holds after success, including validity of returned values |
| Aliasing | Which aliases may exist, which are killed, and what may be written through which pointer |
| Lifetime | How long inputs must live, how long outputs live, and who owns what afterwards |
| Alignment | Required alignment of every pointer, and what misalignment does |
| Thread-safety | Whether concurrent use is permitted, and what synchronization the caller must provide |
| Invalidation effects | What storage, views, handles, or allocator state the operation invalidates |
| Failure state | State after error return and after panic, including what remains owned and usable |

An unsafe operation missing any row does not meet this standard; bringing
existing operations up to it is audit work, and new unsafe operations must
not land without it.

**Implementation status.** The gates are implemented (E0400 outside
`unsafe`); checked operations panicking inside `unsafe` is current
behavior and is now stated normatively. Existing doc comments cover parts
of the contract table unevenly (the `mem` package header is the closest
example); a full contract audit against the table is open.

### D-SAF-7: Debug-mode instrumentation

**Status: Accepted (user-ratified 2026-12-21; originally accepted
2026-12-20).**

**Normative.** Debug instrumentation is opt-in per flag and detects
contract violations during development; it never changes program semantics
and its absence never makes a program less safe. Sanitizer findings are
defined failures with a diagnostic, not UB. The debug allocator's leak and
violation reports are development aids; a clean report does not prove a
program correct (decision 0081).

**Implementation status.** The original text called the debug allocator
planned; it exists now (`mem.heap.debug` / `DebugAllocator` in
`stdlib/mem/src/heap/index.va`, with `deinit` unsafe-gated like other owners),
and `--sanitize` accepts `address`, `leak`, `undefined`, and `thread`
(`src/driver/cli_help.ml`, validation in `src/driver/driver.ml`). Coverage
of each sanitizer is not audited here and must not be overstated; in
particular thread-sanitizer cleanliness is a proof obligation for
concurrency changes, not a standing guarantee.

## Verification obligations

**Normative.** A safety claim is only as good as its proof tests. Each rule
in this chapter needs, as applicable: safe-rejection tests (the dangerous
program fails to compile in safe code and is accepted in `unsafe` where
that is the design), defined-failure tests (the panic or error occurs in
all four modes), unsafe-contract tests (the documented failure state
holds), and compiler verification (`verify_ub_free` on emitted and
optimized IR, LLVM verification, fuzzing, differential mode testing, and
thread-sanitizer runs for concurrency). Proper unit tests for the compiler
itself, not only e2e tests, are required and queued (user, 2026-12-30).
Until a rule has its tests, its implementation status in this chapter must
say so.

**Verification (evidence index).** UB ledger closures: O1 `cd3d606`,
O2 `a75656b`, O3 `5a70ef6`, O12 `fbcae3b`, O14 `2e73da9`, O15 decision 0085
with `26c4a3b`; private fields `95e9519`; backdrop split
`ea13d3a..6c18c8e`; invalidation gate and quarantine `16ee4c7`; capture
classification decision 0086 with `test/e2e/race.t`; atomics, println, and
`parallel_chunks` decision 0087; sync primitives decision 0088 with
`test/e2e/sync.t` and commit `4ff87d9`; internal calling convention
decision 0090 (`74437ba`). Test files named in this chapter:
`test/e2e/intrinsics.t`, `test/e2e/optional_pointer.t`, `test/e2e/race.t`,
`test/e2e/sync.t`, `test/e2e/large_frame.t` (O13 closure),
`test/test_pipeline_smoke.ml`.

## Open items

The no-UB promise is not met while any of these stand. Order follows the
2026-12-30 reconciliation: this specification first, then the provenance
design, the audit of landed invalidation and private-field work against
its proof obligations, the Reader/Writer and
allocation API audits, IR verification, and the Send/Sync
investigation.

| Item | State |
| --- | --- |
| Frame-escape inventory | Complete 2026-12-30: proof program per route in `test/test_mir_escape.ml` and `test/e2e/escape_inventory.t`; holes found and closed are listed under "Frame escape" |
| Pointer provenance model | Blocked pending full design document, no implementation authorized |
| Send/Sync split | Deferred, decision 0086 single classification authoritative |
| Close/wait consume-on-error (O11) | Implemented, must-consume handles, commits `9c5bc60`, `148726d`, `6b46282` |
| File streams outliving close (O11) | Closed 2026-12-30: owning duplicated-descriptor `FileReader`/`FileWriter`, stale erased view removed, runtime proof tests in `test/e2e/file_streams.t` passing with none blocked |
| Containers of must-consume handles | Rejection implemented 2026-12-30 (E0517) for List, Map, Entry, Mutex, RwLock, OnceValue, Frozen, View, and channels for File/Child containment; `Channel(CancelSource)` stays legal; full container ownership is proposed future behavior, not implemented |
| `Map.entries()` mutable view | Implemented 2026-12-30: `[]const Entry(K, V)`, field writes through it rejected, growth quarantine and unsafe `deinit` lifetime as documented under Slices |
| Allocator owner copies | Implemented 2026-12-31: Gpa, Fixed, Arena, DebugAllocator, and FailingAllocator are move-only must-consume owners, views copy and pin inline owners (E0519), deinit consumes, zero owners are defined, container and heap storage of owners are rejected, single-threaded owners do not cross threads, and spawn-failure cleanup deinits moved-in owners. Remaining contract: view, container, allocation, and caller-alias use after reset or deinit is covered only by the unsafe assertion |
| Unsafe gate on close/wait/kill | Removed 2026-12-30: safe code, must-consume verifies the contract; raw descriptor/pid construction has no safe or unsafe spelling today |
| `verify_ub_free` coverage | Implemented 2026-12-31: strict scan on every emitted module, optimized scan after `opt` on every build, `VA_VERIFY_UB_FREE=1` opts `va check` in; semantic precondition checking remains open |
| O13 large-frame `llc` crash (64 KiB, 256 KiB) | Closed 2026-12-30: does not reproduce, both sizes compile and run in all four modes, proof in `test/e2e/large_frame.t` |
| Reader/Writer returned-count validation | Implemented and confirmed 2026-12-30: panic at io boundary all modes, commit `b3b529a`; revisit only if safe user-defined streams become possible |
| Owning allocation versus borrowed view | Design open, affects `mem` API |
| Shared container quarantine and statistics | Design open, per-container today |
| Unsafe contract table conformance | Audit open |
| Formal memory model document | Owed, summary above is the current contract |
| Volatile, asm contracts, mmap lifetime, global initialization, zero-sized types, padding rules, SIMD lane validity beyond stage 1 | Definition areas still to specify |
| macOS kqueue wake, Windows/WASI wake, non-Linux futex path | Unverified platforms |
| Compiler unit tests, fuzzing, differential mode tests | Queued |

## Open questions

- **Q-SAF-1** (Closed 2026-12-20 by D-SAF-12) Hard promise or practical
  guarantee? Hard promise as the normative principle, with implementation
  status stated honestly until met.
- **Q-SAF-2** (Closed 2026-12-20 by D-SAF-8) Checked conversions by
  default? `@int_cast` panics; truncation is explicit.
- **Q-SAF-3** (Closed 2026-12-20 by D-SAF-9) Stack-overflow check? Stack
  probes plus guard pages; `defer` not guaranteed on exhaustion.
- **Q-SAF-4** (Closed 2026-12-20 by D-SAF-10) Does `release-fast` remove
  checks? No; it strips `debug_assert` and debug instrumentation only.
- **Q-SAF-5** (Closed 2026-12-20 by D-SAF-11) Undisableable std
  assertions? `assert` always, `debug_assert` stripped in `release-fast`.

## Contradictions in other documents

Found while writing this chapter, not edited here. Each needs reconciliation
in its own slice:

- [12 Compilation](12-compilation.md) D-CMP-6 table and decision
  [0004](decisions/0004-D-CMP-6-build-modes.md) say `release-fast` has
  "bounds off, overflow wraps". Bounds-off contradicts D-SAF-1 and D-SAF-10
  as implemented; overflow-wraps contradicts D-SAF-2 as superseded
  2026-12-30 and describes the not-yet-updated lowering.
- [11 Systems access](11-systems-access.md) D-SYS-8 says `unsafe` is a
  block "where the compiler's safety guarantees are suspended", and lists
  only raw dereference, asm, and extern calls. That contradicts D-SAF-6:
  checked operations keep panicking inside `unsafe`, and the gated list is
  much longer.
- [07 Memory](07-memory.md) D-MEM-1 repeats the decision 0081 exact
  guarantee in its pre-invalidation-gate form (manual ownership reachable
  from safe-looking code) and says escape and double-free analysis are
  deferred post-v0, which the landed gates and escape checks have overtaken.
- Decision [0081](decisions/0081-mem-contract-and-safety-wording.md) item 1
  has the same stale guarantee wording and calls the debug allocator
  planned; item 9's stage description is likewise overtaken. The decision
  record itself is history and should gain a supersession note rather than
  a rewrite.
- Decision [0086](decisions/0086-data-race-classification.md) says
  synchronized `println` is specified with the runtime lock as follow-up
  and `parallel_chunks` is not built; decision 0087 built both. Decision
  0087 in turn says mutexes, frozen values, and channels remain design
  work; decision 0088 implemented them.
- [known issues](known-issues.md) cancellation entry says join
  cancellation and safe cross-thread explicit cancel wait on the backdrop
  ownership split and that safe code can still double-free through
  unruled-out aliasing; the split has landed (`ea13d3a..6c18c8e`) and
  double-free now requires an `unsafe` assertion, so both sentences need
  updating. Its O13 entry was removed when O13 closed (2026-12-30).
- `AGENTS.md` invariant 3 repeats the pre-gate 0081 wording ("can corrupt
  memory or crash from safe-looking code") and invariant 2 says overflow
  traps in "safe/checked modes", both stale against the invalidation gate
  and the 2026-12-30 overflow ruling.
- [README](README.md) settled table lists D-SAF-2 as "Accepted
  (2026-12-19)" with no note of the 2026-12-30 supersession, and its
  2026-12-21 timeline row says data races require `unsafe` until enforced,
  which decision 0086 has overtaken.

## Cross-references

- Pointer rules and allocators: [07 Memory](07-memory.md).
- Concurrency and classification: [10 Concurrency](10-concurrency.md),
  decisions [0086](decisions/0086-data-race-classification.md),
  [0087](decisions/0087-atomics-println-parallel-chunks.md),
  [0088](decisions/0088-sync-primitives.md).
- The `unsafe` block, FFI, asm, volatile: [11 Systems
  access](11-systems-access.md) D-SYS-8.
- Initialization and zero/null rules: [03 Values](03-values-and-bindings.md)
  D-VAL-5, [07 Memory](07-memory.md) D-MEM-8.
- Errors and panics: [06 Errors](06-errors.md).
- How checks are lowered and elided: [12 Compilation](12-compilation.md).
- Panic behavior and exit codes: [17 Runtime](17-runtime.md).
- Known defects: [known issues](known-issues.md).
