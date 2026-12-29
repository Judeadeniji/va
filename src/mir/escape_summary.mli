val lookup_summary : (string * 'a) list -> string list -> 'a option
val is_mem_allocation_name : string -> bool

val summary_of :
  Mir.type_decl list -> (string * int list) list -> Mir.fn -> int list

val out_summary_of :
  Mir.type_decl list ->
  (string * (int * int) list) list ->
  Mir.fn ->
  (int * int) list

val global_escape_of :
  Mir.type_decl list -> (string * int list) list -> Mir.fn -> int list

val unknown_summary_of :
  Mir.type_decl list -> (string * int list) list -> Mir.fn -> int list
