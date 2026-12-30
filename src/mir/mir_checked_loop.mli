(** Checked-loop versioning: for two recognized loop shapes, emit a runtime
    proof check and a fast clone of the loop whose checked arithmetic is
    wrapping, falling back to the original checked loop whenever the proof does
    not hold. Panic semantics are preserved exactly in every build mode; see the
    implementation for the proof obligations. *)

val version : Mir.module_ -> Mir.module_
