(** In-memory check that emitted [.ll] contains no [poison], [undef], [nsw],
    [nuw], [fast-math], or LLVM [unreachable]. *)

val check : string -> (unit, string) result
