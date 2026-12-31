(** The type transformation behind [@const_cast]: removing constness from a
    value's type, and the safety classification that decides whether the cast
    needs [unsafe] (decision 0102). *)

val strip : Typeck_state.ctx -> Hir.ty -> Hir.ty * bool * string option
(** [strip ctx ty] is the type with every read-only slice [[]const T] in [ty]
    turned into [[]T], whether anything was stripped, and a plain reason when
    the cast cannot strip what the type contains (constness inside a named type
    or a function type, or [str]). Nothing stripped means the value is copied
    unchanged and the cast is safe; something stripped means a writable view of
    read-only storage and the cast requires [unsafe]. *)

val expected : Hir.ty -> Hir.ty
(** The expected type of a [@const_cast] result with constness put back, so the
    argument is checked in its read-only form. *)
