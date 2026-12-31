(** In-memory check that emitted [.ll] contains no [poison], [undef], [nsw],
    [nuw], LLVM [unreachable], or any fast-math flag token ([fast],
    [contract], [reassoc], [nnan], [ninf], [nsz], [arcp], [afn]). The
    floating-point contract is that ordinary arithmetic is never fused,
    reassociated, or approximated by the backend. *)

val check : string -> (unit, string) result
