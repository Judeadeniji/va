(** Bounded least-recently-used cache for language-server analysis. A hit marks
    the entry recent; storing past the cap evicts the least recently used
    entries only, so hot dependency entries survive while one-off document
    entries cycle out. *)

type ('k, 'v) t

val create : cap:int -> ('k, 'v) t
val length : ('k, 'v) t -> int
val find_opt : ('k, 'v) t -> 'k -> 'v option
val replace : ('k, 'v) t -> 'k -> 'v -> unit
val clear : ('k, 'v) t -> unit
val remove_where : ('k, 'v) t -> ('k -> bool) -> unit
