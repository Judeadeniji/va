(** In-memory UB-containment checks on LLVM IR text.

    [check] is the strict scan for IR VA itself emits: no [poison], [undef],
    [nsw], [nuw], LLVM [unreachable], or any fast-math flag token ([fast],
    [contract], [reassoc], [nnan], [ninf], [nsz], [arcp], [afn], and the
    [allow-*] spellings). The floating-point contract is that ordinary
    arithmetic is never fused, reassociated, or approximated by the backend.

    [check_optimized] scans IR after LLVM's [opt] pipeline. Tokens [opt]
    introduces only as proven refinements ([nsw], [nuw], [nnan], [ninf],
    [poison]/[undef] in splat, aggregate-building, phi, dead- argument,
    debug-record, and [freeze] contexts, [unreachable] after a call or in a
    block LLVM named unreachable) are allowed. Tokens that would change
    observable semantics ([contract], [reassoc], [arcp], [afn], [nsz], [fast],
    [allow-*]) and [poison]/[undef]/[unreachable] outside those contexts fail.
*)

val check : string -> (unit, string) result
val check_optimized : string -> (unit, string) result
