(** Clone and pre-scan emission for checked-loop versioning. *)

open Mir_checked_common

val clone_loop : ctx -> loop -> int list -> int * Mir.block list

val scan_blocks :
  ctx -> loop -> Mir.slot -> Int64.t -> Int64.t -> int -> int * Mir.block list
