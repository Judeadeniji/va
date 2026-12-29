(** Validation of [stdlib/builtin/index.va], the declaration file for the
    compiler-filled [builtin] package. The compiler owns the values; the file
    owns the surface shape and documentation. Validating on every import and on
    [va dump --builtin] keeps the two from drifting apart. *)

val validate : target:Va_base.Target.t -> path:string -> (unit, string) result
(** Parse the declaration file at [path] and check that its public enums (names,
    variants, order) and public constants (names, types) match the surface the
    compiler generates. Errors are plain messages naming the mismatch. *)
