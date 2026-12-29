(** Hosted fmt/io runtime IR: fd writes and value formatting for the fmt.print
    family, plus libc exit flushing for extern puts-style programs. Status 0 is
    success, 1 is an IoError; fd -1 is io.sink(). *)

val emit :
  Va_base.Target.t -> syscall:(string * string * int * bool) option -> string
